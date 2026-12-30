import Foundation
import Observation
import OmpRpc

/// One open session: its conversation, what it does now, and the ways to act on it.
@MainActor @Observable
public final class Session {
	/// The reply being written, in the order it comes: some models think, speak and work in turns within one reply.
	public struct Reply: Hashable, Sendable {
		public enum Kind: Hashable, Sendable { case thinking, text, call }

		public struct Block: Hashable, Sendable, Identifiable {
			public let id: Int
			public var kind: Kind
			/// What it thinks or says, or the end of the code it writes.
			public var text = ""
			public var tool: String?
			/// What the call is for.
			public var intent: String?
			public var lines = 0
		}

		public private(set) var blocks: [Block] = []

		public init() {}

		#if DEBUG
			public init(demo: [(Kind, String)]) { blocks = demo.enumerated().map { Block(id: $0.offset, kind: $0.element.0, text: $0.element.1) } }
		#endif

		private mutating func begin(_ kind: Kind) { blocks.append(Block(id: blocks.count, kind: kind)) }

		private mutating func write(_ kind: Kind, _ change: (inout Block) -> Void) {
			if blocks.last?.kind != kind { begin(kind) }
			change(&blocks[blocks.count - 1])
		}

		mutating func add(_ frame: Wire.LiveFrame) {
			switch frame.phase {
			case .thinking: write(.thinking) { _ in }
			case .text: write(.text) { _ in }
			case .tool:
				begin(.call)
				blocks[blocks.count - 1].tool = frame.tool
			default: break
			}
			if let thinking = frame.thinking { write(.thinking) { $0.text += thinking } }
			if let text = frame.text { write(.text) { $0.text += text } }
			if let code = frame.code {
				write(.call) { block in
					(block.text, block.intent, block.lines) = (code, frame.intent, frame.lines ?? 0)
					block.tool = frame.tool ?? block.tool
				}
			}
		}
	}

	public struct RunningTool: Hashable, Sendable {
		public var output = ""
		public var done = false
		public var failed = false
	}

	public struct Notice: Hashable, Sendable, Identifiable {
		public let id = UUID()
		public var isProblem: Bool
		public var text: String
	}

	/// The process it runs in, which changes when it is resumed.
	public internal(set) var pid: Int
	public internal(set) var entries: [Entry] {
		didSet { turns = Turn.turns(of: entries) }
	}
	/// What the conversation shows. The running reply is not in it, so a new word redraws only that.
	public internal(set) var turns: [Turn]
	/// Older entries precede the first one.
	public internal(set) var hasMore: Bool
	public internal(set) var status = Wire.FollowStatus()
	/// The reply being written; its saved entry takes its place.
	public internal(set) var reply: Reply?
	public internal(set) var tools: [String: RunningTool] = [:]
	/// Things to know that no entry keeps, newest last.
	public internal(set) var notices: [Notice] = []
	/// Messages the conversation does not show yet, oldest first.
	public internal(set) var outbox: [Pending]
	/// Shows the conversation as it is now, not only as the phone last saw it.
	public internal(set) var isCurrent = false
	public internal(set) var hasEnded = false

	private let connection: Connection
	private let copy: LocalCopy
	public private(set) var sessionId: String?
	/// The last line of the transcript this phone knows of; more than its last entry when the PC keeps notes of its own.
	private var leaf: String?
	private var fields: [String: JSONValue] = [:]
	private var loadingOlder = false
	/// The message that is being sent now; until it `isOut` it is only being written down.
	private(set) var inFlight: (id: Pending.ID, isOut: Bool)?
	var isOnScreen = false
	/// Called once nothing waits to be sent any more.
	var hasSent: () async -> Void = {}
	/// A follow of it is on its way.
	@ObservationIgnored var isFollowed = false
	/// Follows the computer refused or closed one after another, and when the next may be asked for.
	@ObservationIgnored var refusals = 0
	@ObservationIgnored var notBefore: ContinuousClock.Instant?

	/// The computer would not follow it: the next try waits twice as long as the one before, up to half a minute.
	func refused() {
		refusals += 1
		notBefore = .now + .seconds(min(30, pow(2, Double(refusals))))
	}
	/// The next try of a message that could not be written down.
	@ObservationIgnored private var again: Task<Void, Never>?
	/// What came while the PC asked the session and answered from its file: a message on its way found in there arrived,
	/// once the session itself answered.
	@ObservationIgnored private var heard: [Entry] = []
	/// The PC answered from the session's file and asks the session meanwhile (CONTRACT 3d): the conversation shows, the
	/// user can write, and nothing is concluded of messages on their way until the session itself answers.
	public var isAsking: Bool { status.asking == true }
	/// The follow's answer and its snapshots say so (`agentChanges`): status frames tell only the agents that changed or
	/// came, and in `agentsGone` the ids of those that left; the snapshots tell them whole. Else every status with agents
	/// tells them whole.
	@ObservationIgnored private var tellsAgentsByChange = false
	/// The phone keeps a copy, which an empty conversation has to replace.
	private var isKept = false
	/// The folder it works in, as the list said: with its process, it names what was written before it knew its
	/// conversation.
	@ObservationIgnored var folder: String?
	/// What was written here before a restart, while it did not know its conversation: only a draft now.
	@ObservationIgnored private(set) var draft: StartingNote?
	/// A starting note holds messages of this session that its conversation's copy does not yet.
	@ObservationIgnored private var isNoted = false
	/// The process whose note of before a restart is in a composer now, and how many messages it holds.
	@ObservationIgnored private var heldNote: Int?
	@ObservationIgnored private var heldCount = 0
	/// The copy could not be read, so it must not be replaced by what is known without it.
	private var isCopyClosed = false
	/// Something waits to be sent that the PC has not refused.
	var isSending: Bool { outbox.contains { $0.problem == nil && !$0.isTaken } }

	init(pid: Int, sessionId: String?, connection: Connection, copy: LocalCopy) {
		self.pid = pid
		self.sessionId = sessionId
		self.connection = connection
		self.copy = copy
		let kept = sessionId.flatMap(copy.conversation)
		entries = kept?.entries ?? []
		turns = Turn.turns(of: kept?.entries ?? [])
		hasMore = kept?.hasMore ?? false
		leaf = kept?.leaf
		outbox = kept?.outbox ?? []
		isKept = kept != nil
		isCopyClosed = kept == nil && sessionId.map(copy.isClosed) ?? false
	}

	// MARK: Following

	/// Opens the session, or continues after a lost connection with what is new since then.
	func follow() async throws {
		// The snapshot is applied in its place among the frames: a frame sent after it is never undone by it. Early: a busy
		// session opens at once from its file; a PC without it answers as before.
		tellsAgentsByChange = false
		try await connection.call(Wire.Command.Follow(after: entries.isEmpty ? nil : leaf, early: true), in: pid, opens: true) { [weak self] snapshot in
			self?.apply(snapshot)
		}
	}

	func lostConnection() {
		isCurrent = false
		save()
	}

	/// The PC stopped telling of it: it ended, or its own connection broke.
	func interrupted() {
		isCurrent = false
		reply = nil
		save()
	}

	func save() {
		guard let sessionId else {
			// Nothing to note it under yet but its process and folder: it is held, and comes back as a draft after a quit.
			let waiting = outbox.filter { !$0.sent }
			guard isNoted || !waiting.isEmpty else { return }
			copy.note(StartingNote(pid: pid, folder: folder, messages: waiting))
			isNoted = !waiting.isEmpty
			return
		}
		guard !isCopyClosed, isKept || !entries.isEmpty || !outbox.isEmpty else { return }
		isKept = true
		copy.save(LocalCopy.Conversation(entries: entries, hasMore: hasMore, leaf: leaf, outbox: outbox.filter { !$0.isTaken }), of: sessionId, settling: isNoted ? pid : nil)
		isNoted = false
	}

	/// Shows what was written here before a restart as a draft, never as a message that goes out by itself.
	func restore(_ note: StartingNote) { draft = note }

	/// The draft of before a restart, for the composer, once. Its note stays on disk until `settleDraft()`: until it is
	/// sent or let go, a quit does not lose it.
	public func takeDraft() -> (text: String, images: [Data])? {
		guard let draft else { return nil }
		self.draft = nil
		(heldNote, heldCount) = (draft.pid, draft.messages.count)
		return (draft.text, draft.messages.flatMap(\.images))
	}

	/// Messages of before a restart that are a draft here now, or still to be one: not sent.
	var heldMessages: Int { heldCount + (draft?.messages.count ?? 0) }

	/// The draft of before a restart was let go: the user emptied it.
	public func settleDraft() {
		guard let pid = heldNote else { return }
		(heldNote, heldCount) = (nil, 0)
		copy.removeNote(of: pid)
	}

	func receive(_ frame: Wire.RpcNotification) {
		switch frame {
		case .snapshot(let frame): apply(frame.snapshot)
		case .entry(let frame):
			guard let entry = try? Entry(json: frame.entry) else { return }
			// It can come before the answer to the message; after a break nothing would tell of it any more.
			arrived([entry])
			answered([entry])
			append([entry])
			leaf = entry.id.split(separator: "#").first.map(String.init)
		case .status(let frame):
			merge(frame.status, isWhole: !tellsAgentsByChange)
			// The conversation is known now: what waited for it is noted under it, and goes.
			if let now = status.sessionId, now != sessionId {
				change(to: now)
				save()
				if isCurrent { Task { await deliver() } }
			}
			// One like it can be in line from before: only what the PC took can be in there.
			arrived([], queued: queued, isAmongTaken: true)
		case .live(let frame): live(frame)
		case .tool(let frame):
			var tool = tools[frame.toolCallId] ?? RunningTool()
			if let output = frame.output { tool.output = output }
			tool.done = frame.done ?? false
			tool.failed = frame.isError ?? false
			tools[frame.toolCallId] = tool
		case .rpcAgentEvent(.notice(let frame)): notices = notices.suffix(4) + [Notice(isProblem: frame.level != .info, text: frame.message)]
		default: break
		}
	}

	private func apply(_ snapshot: Wire.FollowSnapshot) {
		let received = snapshot.entries.compactMap { try? Entry(json: $0) }
		fields = [:]
		merge((try? [String: JSONValue](json: snapshot.status)) ?? [:], isWhole: true)
		tellsAgentsByChange = snapshot.agentChanges == true
		// A fork goes on from the same entries, and is another conversation all the same.
		if let now = status.sessionId, now != sessionId { change(to: now) }
		if isCopyClosed { openCopy() }
		let known = Set(entries.map(\.id))
		if snapshot.reset {
			entries = received
			hasMore = snapshot.hasMore
			tools = [:]
		} else {
			append(received)
		}
		reply = snapshot.reply.map { $0.reduce(into: Reply()) { $0.add($1) } }
		leaf = snapshot.leaf ?? received.last?.id ?? leaf
		let new = heard + received.filter { !known.contains($0.id) }
		if isAsking {
			// From the file only: the line, and whether the session took what went out, come with its own answer.
			heard = new
		} else {
			heard = []
			arrived(new, queued: queued)
			// A snapshot after a break can hold the answer: the same as when it comes by itself.
			answered(new)
			settle(isAll: !snapshot.reset)
		}
		isCurrent = true
		save()
		Task { await deliver() }
	}

	/// Another conversation in this terminal. What waits to be sent stays with its own.
	private func change(to next: String) {
		if sessionId != nil {
			save()
			outbox = []
		}
		sessionId = next
		openCopy()
	}

	/// Reads the copy that could not be read while the phone was locked.
	func openClosedCopy() {
		guard isCopyClosed else { return }
		openCopy()
		save()
		Task { await deliver() }
	}

	/// What the phone kept of the conversation waits before what was written since.
	private func openCopy() {
		guard let sessionId else { return }
		let kept = copy.conversation(sessionId)
		isKept = kept != nil
		isCopyClosed = kept == nil && copy.isClosed(sessionId)
		var waiting = kept?.outbox ?? []
		// What the PC tells now does not begin where that copy ends.
		for index in waiting.indices where waiting[index].sent { waiting[index].doubt() }
		outbox = waiting + outbox
	}

	private func append(_ received: [Entry]) {
		var next = entries
		for entry in received {
			if entry.message?.role == "assistant" { reply = nil }
			if let call = entry.message?.toolCallId { tools[call] = nil }
			// The snapshot and the first frames after it can both carry an entry.
			if let known = next.lastIndex(where: { $0.id == entry.id }) { next[known] = entry } else { next.append(entry) }
		}
		entries = next
	}

	/// - Parameter isWhole: its `agents` are all of them; else only those that changed or came, by id, and `agentsGone`
	///   names those that left.
	private func merge(_ changes: [String: JSONValue], isWhole: Bool) {
		for (field, value) in changes where field != "agents" && field != "agentsGone" { fields[field] = value == .null ? nil : value }
		if isWhole {
			if let agents = changes["agents"] { fields["agents"] = agents == .null ? nil : agents }
		} else if changes["agents"] != nil || changes["agentsGone"] != nil {
			let id = { (agent: JSONValue) -> JSONValue? in if case .object(let object) = agent { object["id"] } else { nil } }
			var list: [JSONValue] = if case .array(let known)? = fields["agents"] { known } else { [] }
			if case .array(let changed)? = changes["agents"] {
				for agent in changed {
					if let at = list.firstIndex(where: { id($0) == id(agent) }) { list[at] = agent } else { list.append(agent) }
				}
			}
			if case .array(let gone)? = changes["agentsGone"] { list.removeAll { agent in gone.contains { $0 == id(agent) } } }
			fields["agents"] = .array(list)
		}
		if let status = try? Wire.FollowStatus(json: fields) { self.status = status }
	}

	private func live(_ frame: Wire.LiveFrame) {
		if frame.phase == .end { return reply = nil }
		var next = frame.phase == .start ? Reply() : reply ?? Reply()
		next.add(frame)
		reply = next
	}

	/// Loads the page above the first entry.
	public func loadOlder() async throws {
		guard hasMore, isCurrent, !loadingOlder, let first = entries.first else { return }
		loadingOlder = true
		defer { loadingOlder = false }
		let page = try await connection.call(Wire.Command.GetHistoryPage(before: first.id, limit: 30, compact: true), in: pid)
		guard entries.first?.id == first.id else { return }
		entries.insert(contentsOf: page.entries.compactMap { try? Entry(json: $0) }, at: 0)
		hasMore = page.hasMore
	}

	/// One entry with everything a page leaves out.
	public func whole(_ entry: String) async throws -> Entry {
		try await Self.decoded(try await connection.call(Wire.Command.GetEntry(entryId: entry), in: pid).entry)
	}

	/// A whole entry can have megabytes.
	@concurrent private nonisolated static func decoded(_ json: [String: JSONValue]) async throws -> Entry { try Entry(json: json) }

	/// What an agent wrote after `byte` of its transcript, and where to go on.
	public func transcript(of agent: String, from byte: Int) async throws -> (entries: [Entry], next: Int, reset: Bool) {
		let page = try await connection.call(
			Wire.Command.GetSubagentMessages(subagentId: agent, fromByte: byte, compact: true), in: pid)
		return (page.entries.compactMap { try? Entry(json: $0) }, page.nextByte, page.reset)
	}

	// MARK: Acting

	public func run<Command: WireCommand>(_ command: Command) async throws -> Command.Response {
		try await connection.call(command, in: pid)
	}

	/// Sends a message, now or as soon as the PC can be reached. While the session works, it steers it.
	/// - Parameter isComposed: the composer's own message, which holds the draft of before a restart if it took one; a
	///   command of a button does not.
	public func send(_ text: String, images: [Data] = [], isComposed: Bool = false) {
		outbox.append(Pending(text: text, images: images))
		// A draft of before a restart goes out in this message: its note goes once the message is noted in its place, and
		// stays when that cannot be written. Without a conversation yet, the new note takes the old one's place.
		if isComposed, heldNote != nil { (isNoted, heldNote, heldCount) = (true, nil, 0) }
		save()
		Task { await deliver() }
	}

	/// Changes a message that waits in the PC's line, where it stands: the same number, the same place (CONTRACT 3e). True
	/// once it is changed; false when the agent has it already and nothing changed: the new text is then the caller's to
	/// keep in the message field, never sent by itself.
	/// - Parameter submission: the number the message went out with, as `status.taken` names it.
	public func edit(_ submission: String, to text: String, images: [Data] = []) async throws -> Bool {
		let pictures = images.map { Wire.ImageContent(data: $0.base64EncodedString(), mimeType: "image/jpeg") }
		return try await run(Wire.Command.EditQueuedMessage(submission: submission, message: text, images: pictures.isEmpty ? nil : pictures)).edited
	}

	public func discard(_ message: Pending.ID) {
		outbox.removeAll { $0.id == message }
		save()
	}

	public func retry(_ message: Pending.ID) {
		guard let index = outbox.firstIndex(where: { $0.id == message }) else { return }
		outbox[index].problem = nil
		Task { await deliver() }
	}

	/// The agent answered: a message the PC took before is in the conversation by now, if in other words, as a prompt
	/// template is, or as pictures only, which no text finds.
	private func answered(_ received: [Entry]) {
		if received.contains(where: { $0.message?.role == "assistant" }) { outbox.removeAll(where: \.isTaken) }
	}

	/// What waits in line on the PC, which shows it.
	private var queued: [String] { (status.steering ?? []) + (status.followUp ?? []) }

	/// Drops messages that went out and are on the PC: among its entries, or in line there.
	private func arrived(_ entries: [Entry], queued: [String] = [], isAmongTaken: Bool = false) {
		var there = queued.map { (text: $0, left: 0) }
		for entry in entries where entry.message?.role == "user" {
			// The PC cuts and counts in UTF-16, so also within a character.
			there.append((entry.text, entry.blocks.reduce(0) { $0 + ($1.type == "text" ? $1.elided ?? 0 : 0) }))
		}
		there.removeAll { $0.text.isEmpty }
		outbox.removeAll { message in
			guard message.sent, message.isTaken || !isAmongTaken, message.id != inFlight?.id || inFlight?.isOut == true, let index = there.firstIndex(where: { message.text.utf16.starts(with: $0.text.utf16) && message.text.utf16.count == $0.text.utf16.count + $0.left }) else { return false }
			there.remove(at: index)
			return true
		}
	}

	/// What went out before a break and is not on the PC goes out again, unless it may have arrived all the same: when
	/// the PC did not tell all that came since, or when it leaves no trace to find, as a command or only photos. Then the
	/// owner decides.
	private func settle(isAll: Bool) {
		// The PC also tells all of it when no connection was lost, and the answer to this one still comes then.
		for index in outbox.indices where outbox[index].sent && !outbox[index].isTaken && outbox[index].id != inFlight?.id {
			if !isAll || outbox[index].text.isEmpty || outbox[index].text.hasPrefix("/") { outbox[index].doubt() } else { outbox[index].sent = false }
		}
	}

	private func deliver() async {
		guard inFlight == nil else { return }
		again?.cancel()
		again = nil
		defer {
			inFlight = nil
			if !isSending { Task { await hasSent() } }
		}
		while isCurrent, let index = outbox.firstIndex(where: { $0.problem == nil && !$0.sent }) {
			// Nothing is sent that could not be noted under its conversation first.
			guard sessionId != nil else {
				for index in outbox.indices where outbox[index].problem == nil && !outbox[index].sent { outbox[index].waits = .starting }
				return
			}
			outbox[index].sent = true
			outbox[index].waits = nil
			let message = outbox[index]
			let conversation = sessionId
			inFlight = (message.id, false)
			// Written down first: should the app end now, it does not go out again unasked. What could not be written
			// is not sent: a copy that still has it unsent would send it again after a restart.
			save()
			do {
				if let conversation { try await copy.flush(conversation) }
			} catch {
				if let index = outbox.firstIndex(where: { $0.id == message.id }) {
					outbox[index].sent = false
					outbox[index].waits = .unwritten(error.localizedDescription)
				}
				// Nothing tells when writing works again: it is tried again in a while.
				again = Task { [weak self] in
					try? await Task.sleep(for: .seconds(5))
					if !Task.isCancelled { await self?.deliver() }
				}
				return
			}
			guard isCurrent, sessionId == conversation, outbox.contains(where: { $0.id == message.id }) else { continue }
			inFlight = (message.id, true)
			do {
				let images = message.images.map { Wire.ImageContent(data: $0.base64EncodedString(), mimeType: "image/jpeg") }
				// The terminal can show another conversation by the time it arrives.
				let taken = try await run(
					Wire.Command.Prompt(message: message.text, images: images.isEmpty ? nil : images, streamingBehavior: .steer, sessionId: conversation))
				// A command is done with; a message stays until the conversation has it, unless it is there already.
				if taken.agentInvoked != nil {
					outbox.removeAll { $0.id == message.id }
				} else if let index = outbox.firstIndex(where: { $0.id == message.id }) {
					outbox[index].isTaken = true
				}
			} catch LinkError.refused(let reason) {
				if let index = outbox.firstIndex(where: { $0.id == message.id }) {
					outbox[index].sent = false
					outbox[index].problem = reason
				}
			} catch { return }
			save()
		}
	}
}
