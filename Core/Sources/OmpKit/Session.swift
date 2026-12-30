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
		didSet {
			// Entries added after the others, as a live session writes them, are read once each; any other change reads
			// them all again.
			if !isReplacing, let added = Self.added(to: oldValue, in: entries) {
				building.add(added)
			} else {
				building = Turn.Building()
				building.add(entries)
			}
			turns = building.turns
		}
	}
	@ObservationIgnored private var building = Turn.Building()
	/// An entry there was is written again in its place: all are read anew.
	@ObservationIgnored private var isReplacing = false

	/// What came after the entries there were, which stand where they stood: the same first, the same last.
	private static func added(to old: [Entry], in new: [Entry]) -> ArraySlice<Entry>? {
		guard new.count >= old.count, !old.isEmpty, old.first?.id == new.first?.id, old.last == new[old.count - 1] else { return nil }
		return new[old.count...]
	}
	/// What the conversation shows. The running reply is not in it, so a new word redraws only that.
	public internal(set) var turns: [Turn] { didSet { version += 1 } }
	/// Another one with each change of the turns, to know them the same without comparing them.
	@ObservationIgnored public private(set) var version = 0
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
	/// The message that is being sent now; until it `isOut` it is only being written down. In an older session, `seen`
	/// tells that an entry with its words came before its answer.
	private(set) var inFlight: (id: Pending.ID, isOut: Bool, seen: Bool)?
	/// The PC's line as the last status told it, in an older session: only what comes into it since tells of a message.
	@ObservationIgnored private var line: [String] = []
	/// What came during a break is not all here: the newest page came in its place, without the entry the app knew last
	/// before it. Until it is, nothing is taken for taken back or for never arrived.
	@ObservationIgnored private var gap: String?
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
	/// The page the PC answered from the session's file while it asks the session (CONTRACT 3d, the app's rule): kept
	/// unseen, in memory only, and read together with the session's own snapshot, which comes as an increment on it.
	@ObservationIgnored private var early: (entries: [Entry], reset: Bool, hasMore: Bool, leaf: String?)?
	/// Whether a follow's work is under way: one at a time.
	@ObservationIgnored private var isDelivering = false
	/// Words that go back to the message field: a change of our waiting message that did not take (the agent had the
	/// message already, or it came into the conversation in its old words), or our message the user took back. Kept on
	/// disk, by number, until the view gave them back to the user, once: this is the one place they come from.
	public private(set) var editsNotTaken: [EditNotTaken] = []

	/// A change whose message came into the conversation so cut that the entry could not tell whether it took: its answer
	/// tells, or the whole entry.
	struct EditUnsettled: Codable, Hashable, Sendable {
		let submission: String
		let edit: Pending.Edit
		/// The message's entry.
		let entry: String
	}

	@ObservationIgnored private var editsUnsettled: [EditUnsettled] = []
	/// Changes whose whole entry is being asked for.
	@ObservationIgnored private var resolving: Set<UUID> = []

	public struct EditNotTaken: Codable, Hashable, Sendable, Identifiable {
		public let submission: String
		public let edit: Pending.Edit
		/// Why they come back, which the field tells: nothing for a message taken back in time.
		public let why: Why
		public var id: String { submission }

		public enum Why: String, Codable, Sendable {
			/// A change came too late: the agent had the message, the PC said no, or it was written in its old words.
			case late
			/// The user took the message back before the agent had it.
			case takenBack
		}

		init(submission: String, edit: Pending.Edit, why: Why) {
			(self.submission, self.edit, self.why) = (submission, edit, why)
		}

		/// Kept before the reason was: those were all changes that came too late.
		public init(from decoder: any Decoder) throws {
			let values = try decoder.container(keyedBy: CodingKeys.self)
			submission = try values.decode(String.self, forKey: .submission)
			edit = try values.decode(Pending.Edit.self, forKey: .edit)
			why = try values.decodeIfPresent(Why.self, forKey: .why) ?? .late
		}
	}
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
	private(set) var isCopyClosed = false
	/// Something waits to be sent that the PC has not refused.
	var isSending: Bool { outbox.contains { $0.problem == nil && !$0.isTaken } }
	/// The PC knows messages by their numbers (CONTRACT 3c): its status tells what it took, and an entry which message it
	/// came of. An older one says neither, and the text decides.
	private var knowsNumbers: Bool { status.taken != nil }

	/// What waits for the conversation, less what the PC's line shows already: that shows there. In an older session the
	/// line ends a message, so nothing more is left out for it.
	public var waiting: [Pending] {
		guard knowsNumbers else { return outbox }
		var line = (status.steering ?? []) + (status.followUp ?? [])
		return outbox.filter { message in
			guard message.isTaken, let index = line.firstIndex(of: message.text) else { return true }
			line.remove(at: index)
			return false
		}
	}

	/// The numbers of the messages the conversation shows, those that wait in it and those it has: a line of what waits
	/// need not show them again. The PC tells that one waits no more a moment after its entry.
	public var shownNumbers: Set<String> { Set(outbox.map(\.submission)).union(entries.suffix(60).compactMap(\.submitted)) }

	init(pid: Int, sessionId: String?, connection: Connection, copy: LocalCopy) {
		self.pid = pid
		self.sessionId = sessionId
		self.connection = connection
		self.copy = copy
		let kept = sessionId.flatMap(copy.conversation)
		building.add(kept?.entries ?? [])
		entries = kept?.entries ?? []
		turns = building.turns
		hasMore = kept?.hasMore ?? false
		leaf = kept?.leaf
		gap = kept?.gap
		editsNotTaken = kept?.editsNotTaken ?? []
		editsUnsettled = kept?.editsUnsettled ?? []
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
		// The session tells them again right after the answer, from the process it runs in now.
		(canEditWaiting, canRemoveWaiting) = (false, false)
		early = nil
		try await connection.call(Wire.Command.Follow(after: entries.isEmpty ? nil : leaf, early: true), in: pid, opens: true) { [weak self] snapshot in
			self?.apply(snapshot)
		}
	}

	/// Opened again after it was let go, in the process that has its conversation now. What the last one refused is over.
	func goesOn(in pid: Int) {
		self.pid = pid
		(hasEnded, refusals, notBefore) = (false, 0, nil)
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
		copy.save(LocalCopy.Conversation(entries: entries, hasMore: hasMore, leaf: leaf, outbox: outbox, gap: gap, editsNotTaken: editsNotTaken, editsUnsettled: editsUnsettled), of: sessionId, settling: isNoted ? pid : nil)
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
		// The session told something of itself after the answer to its follow: the follow took, and a next one need not
		// wait. Its `ready`, which comes with every answer, does not count.
		switch frame {
		case .entry, .status, .live, .tool: if isCurrent { (refusals, notBefore) = (0, nil) }
		default: break
		}
		switch frame {
		case .snapshot(let frame): apply(frame.snapshot)
		case .entry(let frame):
			guard let entry = try? Entry(json: frame.entry) else { return }
			// While the PC asks the session, what its file tells is kept unseen with the early page, and read with the
			// session's own answer (CONTRACT 3d): it can be of another conversation, and nothing is concluded from it.
			if isAsking, var page = early {
				if let known = page.entries.lastIndex(where: { $0.id == entry.id }) { page.entries[known] = entry } else { page.entries.append(entry) }
				early = page
				return
			}
			// It can come before the answer to the message; after a break nothing would tell of it any more.
			arrived([entry])
			append([entry])
			leaf = entry.id.split(separator: "#").first.map(String.init)
		case .status(let frame):
			merge(frame.status, isWhole: !tellsAgentsByChange)
			// While the PC asks the session, a status gives the title and state to show, and nothing else: not another
			// conversation, not what was taken (CONTRACT 3d). The session's own answer tells those.
			guard !isAsking else { return }
			// The conversation is known now: what waited for it is noted under it, and goes.
			if let now = status.sessionId, now != sessionId {
				change(to: now)
				reconcile()
				save()
				if isCurrent { Task { await deliver() } }
			}
			// Its status tells what it took whole, whenever that changes; an older one has a line that only text tells of.
			if frame.status["taken"] != nil { listed(afterFollow: false) } else if !knowsNumbers { inLine() }
		case .live(let frame): live(frame)
		case .tool(let frame):
			var tool = tools[frame.toolCallId] ?? RunningTool()
			if let output = frame.output { tool.output = output }
			tool.done = frame.done ?? false
			tool.failed = frame.isError ?? false
			tools[frame.toolCallId] = tool
		case .ready(let ready):
			canEditWaiting = ready.supportsEditQueuedMessage == true
			canRemoveWaiting = ready.supportsRemoveWaitingMessage == true
		case .rpcAgentEvent(.notice(let frame)): notices = notices.suffix(4) + [Notice(isProblem: frame.level != .info, text: frame.message)]
		default: break
		}
	}

	private func apply(_ snapshot: Wire.FollowSnapshot) {
		let received = snapshot.entries.compactMap { try? Entry(json: $0) }
		fields = [:]
		merge((try? [String: JSONValue](json: snapshot.status)) ?? [:], isWhole: true)
		tellsAgentsByChange = snapshot.agentChanges == true
		if isCopyClosed { openCopy() }
		if isAsking {
			// From the file, while the PC asks the session: kept unseen. The copy the app knows shows meanwhile, with the
			// early status's title and state; nothing else changes (CONTRACT 3d, the app's rule).
			early = (received, snapshot.reset, snapshot.hasMore, snapshot.leaf ?? received.last?.id)
			isCurrent = true
			return
		}
		// The session's own snapshot: an increment on the early page, or the conversation anew. Read together, once.
		var (page, reset, more) = (received, snapshot.reset, snapshot.hasMore)
		if let early, !snapshot.reset {
			let ids = Set(early.entries.map(\.id))
			(page, reset, more) = (early.entries + received.filter { !ids.contains($0.id) }, early.reset, early.hasMore)
		}
		early = nil
		let before = entries.last?.id
		// A fork goes on from the same entries, and is another conversation all the same.
		if let now = status.sessionId, now != sessionId { change(to: now) }
		let known = Set(entries.map(\.id))
		show(page, reset: reset, hasMore: more)
		reply = snapshot.reply.map { $0.reduce(into: Reply()) { $0.add($1) } }
		leaf = snapshot.leaf ?? page.last?.id ?? leaf
		// Only the newest page came, and where the app was before the break is not on it: what came between is read first,
		// for what went out before the break. A gap stays open until it is read, also through another follow; all of the
		// history closes it. One with nothing waiting for it is not kept.
		if reset {
			let end = gap ?? before
			let outstanding = outbox.indices.filter { outbox[$0].sent || outbox[$0].isTaken || outbox[$0].isBeforeGap }
			gap = more && !outstanding.isEmpty ? end.flatMap { id in page.contains { $0.id == id } ? nil : id } : nil
			for index in outbox.indices { outbox[index].isBeforeGap = gap != nil && outstanding.contains(index) }
		}
		// What is new is read as if it came by itself, and so is the line: all of it is news to a follow.
		arrived(entries.filter { !known.contains($0.id) })
		line = []
		if knowsNumbers { listed(afterFollow: true) } else { inLine(); settle() }
		isCurrent = true
		save()
		// Changes whose outcome is still open are asked after every follow the session answered, also one that brought
		// nothing new: a restart or a lost answer leaves them there.
		resolveUnsettled()
		Task {
			await fillGap()
			await deliver()
		}
	}

	/// What a snapshot brings, in place of what shows or after it.
	private func show(_ received: [Entry], reset: Bool, hasMore: Bool) {
		if reset {
			entries = received
			self.hasMore = hasMore
			tools = [:]
		} else {
			append(received)
		}
	}

	/// Reads the pages between the newest one and the entry the app knew last before the break, so that what is waited
	/// for is found by its number before anything is taken for taken back or for never arrived.
	private func fillGap() async {
		guard gap != nil, outbox.contains(where: \.isBeforeGap) else { return }
		while gap != nil, isCurrent {
			let first = entries.first?.id
			do { try await loadOlder() } catch { return }
			// Read by the user meanwhile, or nothing more to read: the next follow tries again.
			guard entries.first?.id != first else { return }
		}
	}

	/// Another conversation in this terminal. What waits to be sent stays with its own.
	private func change(to next: String) {
		// What the PC took goes along: a fork keeps its line, numbers and all, and a new or resumed conversation at the
		// terminal leaves it out of what it takes, which tells that it was taken back there.
		let along = knowsNumbers ? outbox.filter(\.isTaken) : []
		if sessionId != nil {
			outbox.removeAll(where: \.isTaken)
			save()
			outbox = []
		}
		sessionId = next
		openCopy()
		outbox += along
	}

	/// Reads the copy that could not be read while the phone was locked.
	func openClosedCopy() {
		guard isCopyClosed else { return }
		openCopy()
		// Until a follow, nothing tells what came of it.
		if isCurrent { reconcile() }
		save()
		Task { await deliver() }
	}

	/// What the phone kept of the conversation waits before what was written since.
	private func openCopy() {
		guard let sessionId else { return }
		let kept = copy.conversation(sessionId)
		gap = kept?.gap
		editsNotTaken = kept?.editsNotTaken ?? []
		editsUnsettled = kept?.editsUnsettled ?? []
		isKept = kept != nil
		isCopyClosed = kept == nil && copy.isClosed(sessionId)
		// What went out of it, and what the PC took, is settled by the follow, which tells what came since.
		outbox = (kept?.outbox ?? []) + outbox
	}

	private func append(_ received: [Entry]) {
		var next = entries
		for entry in received {
			if entry.message?.role == "assistant" { reply = nil }
			if let call = entry.message?.toolCallId { tools[call] = nil }
			// The snapshot and the first frames after it can both carry an entry.
			if let known = next.lastIndex(where: { $0.id == entry.id }) {
				next[known] = entry
				isReplacing = true
			} else {
				next.append(entry)
			}
		}
		entries = next
		isReplacing = false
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
		// While the PC asks the session, the conversation can be another by its answer: nothing is read before it.
		guard hasMore, isCurrent, !isAsking, !loadingOlder, let first = entries.first else { return }
		loadingOlder = true
		defer { loadingOlder = false }
		let page = try await connection.call(Wire.Command.GetHistoryPage(before: first.id, limit: 30, compact: true), in: pid)
		guard entries.first?.id == first.id else { return }
		let older = page.entries.compactMap { try? Entry(json: $0) }
		entries.insert(contentsOf: older, at: 0)
		hasMore = page.hasMore
		// What came during a break, after the entry the app knew last, is read as if it came by itself.
		if let end = gap { arrived(older.firstIndex { $0.id == end }.map { Array(older[($0 + 1)...]) } ?? older) }
		// A number found later always wins.
		let numbers = Set(older.compactMap(\.submitted))
		if outbox.contains(where: { numbers.contains($0.submission) }) {
			outbox.removeAll { numbers.contains($0.submission) }
			save()
		}
		// What came during the break is all here now: what waited for it is decided.
		if let end = gap, !hasMore || entries.contains(where: { $0.id == end }) {
			gap = nil
			for index in outbox.indices { outbox[index].isBeforeGap = false }
			if knowsNumbers { listed(afterFollow: true) }
			save()
		}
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

	/// Changes a message of ours that waits in the PC's line, where it stands: the same number, the same place (CONTRACT
	/// 3e). True once it is changed; false when the agent has it already and nothing changed: the new words are then the
	/// caller's to keep in the message field, never sent by themselves. The change is on disk before it goes, and stays
	/// there until its outcome is known: an answer, or the message's own entry.
	/// - Parameters:
	///   - submission: the number the message went out with, as `status.waiting` names it.
	///   - images: none keeps its pictures, an empty list takes them away, a list puts these in their place.
	/// - Throws: `LinkError.refused` when it cannot go now: not followed, the PC still asking, a session that does not take
	///   edits, not ours, or a change of it still open.
	public func edit(_ submission: String, to text: String, images: [Data]? = nil) async throws -> Bool {
		guard isCurrent, !isAsking else { throw LinkError.refused("The session is not followed now.") }
		guard canEdit(submission), let index = outbox.firstIndex(where: { $0.submission == submission }) else {
			throw LinkError.refused("This message cannot be changed here.")
		}
		let change = Pending.Edit(text: text, images: images)
		outbox[index].editing = change
		save()
		// A change is settled once, by whichever tells first: its answer, its message's entry, or the message's withdrawal
		// at the terminal; only a lost answer leaves it to the other two. One settled already is not settled again, so its
		// words come back once, and only while this change is still open, in whatever conversation its message is now: a
		// later change of the same message, after Send Again, is not this one's to settle.
		func settled(_ edited: Bool, givesBack: Bool) {
			guard let at = outbox.firstIndex(where: { $0.editing?.id == change.id }) else { return finish(change.id, givesBack: givesBack) }
			if edited {
				outbox[at].text = text
				if let images { outbox[at].images = images }
			}
			outbox[at].editing = nil
			if givesBack { notTaken(submission, change) }
			save()
		}
		do {
			if let sessionId { try await copy.flush(sessionId) }
		} catch {
			// Not written down: it does not go, and the words are still in the field they were changed in.
			settled(false, givesBack: false)
			throw error
		}
		// Its entry came meanwhile: it never went, and what the entry could not tell is known now.
		guard outbox.contains(where: { $0.editing?.id == change.id }) else {
			finish(change.id, givesBack: true)
			return false
		}
		let pictures = images.map { $0.map { Wire.ImageContent(data: $0.base64EncodedString(), mimeType: "image/jpeg") } }
		let edited: Bool
		do {
			edited = try await run(Wire.Command.EditQueuedMessage(submission: submission, message: text, images: pictures)).edited
		} catch LinkError.refused(let reason) {
			// The PC said no: nothing changed.
			settled(false, givesBack: true)
			throw LinkError.refused(reason)
		}
		settled(edited, givesBack: !edited)
		return edited
	}

	/// The session's own process changes a waiting message where it stands: its `ready`, which comes right after each
	/// follow's answer, says `supportsEditQueuedMessage`. False until it came, and elsewhere (`omp --mode rpc`, an older
	/// session): there editing is not offered.
	public private(set) var canEditWaiting = false

	/// This waiting message can be changed here: the session takes edits, and the message is ours, whose whole text and
	/// pictures the app has by its number. `status.waiting` tells only a label of the others.
	public func canEdit(_ submission: String) -> Bool {
		canEditWaiting && !isAsking && waits(submission) && outbox.contains { $0.submission == submission && $0.editing == nil && !$0.isTakingBack }
	}

	/// It stands in the PC's line, which a session that changes or takes back by number tells whole (`waiting`, absent
	/// when nothing waits): one the agent has already is out of it, though it may not be written down yet.
	private func waits(_ submission: String) -> Bool {
		status.waiting?.contains { $0.submission == submission } == true
	}

	/// The session's own process takes a waiting message out of its line by its number: its `ready` says
	/// `supportsRemoveWaitingMessage`. False until it came; elsewhere nothing is taken back by number.
	public private(set) var canRemoveWaiting = false

	/// This message of ours waits in the PC's line and can be taken out of it here, by its number.
	public func canTakeBack(_ submission: String) -> Bool {
		canRemoveWaiting && !isAsking && waits(submission) && outbox.contains { $0.submission == submission && $0.isTaken && $0.editing == nil && !$0.isTakingBack }
	}

	/// Takes a message of ours out of the PC's line by its number (CONTRACT 3e): text never decides which message goes.
	/// True once it is out: its words and pictures go back to the message field through `editsNotTaken`. False when the
	/// agent has it already: its entry comes.
	/// - Throws: `LinkError.refused` when it cannot go now: not followed, the PC still asking, a session that does not take
	///   it, not ours, not waiting, or a change of it still open.
	public func takeBack(_ submission: String) async throws -> Bool {
		guard isCurrent, !isAsking else { throw LinkError.refused("The session is not followed now.") }
		guard canTakeBack(submission), let index = outbox.firstIndex(where: { $0.submission == submission }) else {
			throw LinkError.refused("This message cannot be taken back here.")
		}
		outbox[index].isTakingBack = true
		let removed: Bool
		do {
			removed = try await run(Wire.Command.RemoveWaitingMessage(submission: submission)).removed
		} catch {
			stopTakingBack(submission)
			throw error
		}
		// Its entry may have come meanwhile: then it is not here any more.
		guard removed, let at = outbox.firstIndex(where: { $0.submission == submission }) else {
			stopTakingBack(submission)
			return false
		}
		let message = outbox.remove(at: at)
		editsNotTaken.removeAll { $0.submission == submission }
		editsNotTaken.append(EditNotTaken(submission: submission, edit: Pending.Edit(text: message.text, images: message.images), why: .takenBack))
		save()
		return true
	}

	private func stopTakingBack(_ submission: String) {
		guard let index = outbox.firstIndex(where: { $0.submission == submission }) else { return }
		outbox[index].isTakingBack = false
		// A status that dropped it meanwhile, while the PC still had it, is read now.
		listed(afterFollow: false)
	}

	/// The view gave the words of a change that did not take back to the user.
	public func forgetEditNotTaken(_ submission: String) {
		editsNotTaken.removeAll { $0.submission == submission }
		save()
	}

	/// The caller writes it down, together with what else settled.
	private func notTaken(_ submission: String, _ change: Pending.Edit) {
		guard !editsNotTaken.contains(where: { $0.submission == submission }) else { return }
		editsNotTaken.append(EditNotTaken(submission: submission, edit: change, why: .late))
	}

	public func discard(_ message: Pending.ID) {
		outbox.removeAll { $0.id == message }
		save()
	}

	public func retry(_ message: Pending.ID) {
		guard let index = outbox.firstIndex(where: { $0.id == message }) else { return }
		outbox[index].retry()
		save()
		Task { await deliver() }
	}

	/// What came into the conversation, in its order. A message with its number is there. In an older session its words
	/// tell, once the PC took it; or, in other words as a template is or as pictures only, a user message that came after
	/// it was taken and the agent's answer after that.
	private func arrived(_ received: [Entry]) {
		var settled = false
		defer {
			// What its entry settled is written down at once, together: the message gone, its change's outcome kept.
			if settled {
				save()
				resolveUnsettled()
			}
		}
		for entry in received {
			if let number = entry.submitted {
				if let message = outbox.first(where: { $0.submission == number }) {
					settle(message, by: entry)
					outbox.removeAll { $0.submission == number }
					settled = true
				}
				continue
			}
			guard !knowsNumbers else { continue }
			switch entry.message?.role {
			case "user": said(entry)
			case "assistant": outbox.removeAll(where: \.isFollowed)
			default: break
			}
		}
	}

	/// A user message in an older session: the oldest one taken, or sent with its answer lost, with these words and
	/// pictures is in the conversation. One that matches none may be one taken in other words. The one on its way is not
	/// done with before its answer, which can still be a refusal; that it came is kept for then.
	private func said(_ entry: Entry) {
		let words = (entry.text, entry.blocks.reduce(0) { $0 + ($1.type == "text" ? $1.elided ?? 0 : 0) })
		let pictures = entry.blocks.count { $0.type == "image" }
		if let index = outbox.firstIndex(where: { ($0.isTaken || $0.sent && $0.id != inFlight?.id) && $0.matches(words.0, cut: words.1, pictures: pictures) }) {
			outbox.remove(at: index)
		} else if let flight = inFlight, flight.isOut, !flight.seen, outbox.first(where: { $0.id == flight.id })?.matches(words.0, cut: words.1, pictures: pictures) == true {
			inFlight?.seen = true
		} else if let index = outbox.firstIndex(where: { $0.isTaken && !$0.isFollowed }) {
			outbox[index].isFollowed = true
		}
	}

	/// The PC's line in an older session: each text that came into it since the last status is one message taken, the
	/// oldest with those words. One that was there before tells of none: it may be another's.
	private func inLine() {
		let now = (status.steering ?? []) + (status.followUp ?? [])
		var new = now
		for text in line { if let index = new.firstIndex(of: text) { new.remove(at: index) } }
		line = now
		for text in new where !text.isEmpty {
			if let index = outbox.firstIndex(where: { $0.isTaken && $0.text == text }) { outbox.remove(at: index) }
		}
	}

	/// What the PC took and has not written down yet, as its status tells it whole (CONTRACT 3c), kept on disk at once.
	/// A follow tells it after what came since. Only a message the PC never had goes again by itself, and only one that
	/// went with its number; one the PC had and has no more, and is not in the conversation, was taken back. Until what
	/// came during a break is all here, nothing is decided.
	private func listed(afterFollow: Bool) {
		let taken = Set((status.taken ?? []).map(\.submission))
		var changed = false
		for index in outbox.indices {
			let message = outbox[index]
			if taken.contains(message.submission) {
				guard !message.isListed || !message.isTaken || message.problem != nil else { continue }
				(outbox[index].sent, outbox[index].isTaken, outbox[index].isListed) = (true, true, true)
				(outbox[index].problem, outbox[index].isTakenBack, outbox[index].isInDoubt) = (nil, false, false)
				changed = true
			} else if message.id == inFlight?.id || message.isTakingBack || gap != nil && message.isBeforeGap {
				// On its way to the PC or back, or out before a break whose history is not all read: a status without it
				// tells nothing yet.
				continue
			} else if message.isListed || afterFollow && message.isNumbered && message.isTaken {
				// Its entry comes before the status that drops it: without one, it was taken back at the terminal.
				outbox[index].takenBack()
				changed = true
			} else if afterFollow, message.sent || message.isTaken {
				// Never had: it goes again under its number. Without one, nothing tells whether it arrived.
				if message.isNumbered {
					outbox[index].again()
				} else {
					outbox[index].doubt(message.isCommand ? "It may have run already." : "It may have arrived already.")
				}
				changed = true
			}
		}
		if changed { save() }
	}

	/// The PC's answer to a message, in its place among the frames. A command that makes no entry is done with, and so
	/// is any command, which nothing could tell of later. The PC lists what it took before it answers: a numbered message
	/// it does not list is in the conversation already. In an older session, its words may have come already.
	private func answered(_ message: Pending, _ answer: Wire.PromptAck) {
		guard let index = outbox.firstIndex(where: { $0.id == message.id }) else { return }
		let isThere = knowsNumbers ? message.isCommand || !(status.taken ?? []).contains { $0.submission == message.submission } : inFlight?.seen == true
		// Answered: from here on a status that drops it tells of it, also before the next one goes.
		if inFlight?.id == message.id { inFlight = nil }
		if answer.cancelled == true {
			// An interrupt or a change of conversation reached the session first: it never takes this one.
			outbox[index].takenBack()
		} else if answer.agentInvoked != nil || isThere {
			outbox.remove(at: index)
		} else {
			outbox[index].isTaken = true
			if knowsNumbers { outbox[index].isListed = true }
		}
		save()
	}

	/// What went out of a copy just read, against what the PC tells now, as after a follow.
	private func reconcile() {
		if knowsNumbers {
			let there = Dictionary(entries.compactMap { entry in entry.submitted.map { ($0, entry) } }, uniquingKeysWith: { _, last in last })
			for message in outbox { if let entry = there[message.submission] { settle(message, by: entry) } }
			outbox.removeAll { there[$0.submission] != nil }
			listed(afterFollow: true)
			save()
			resolveUnsettled()
		} else {
			settle()
		}
	}

	/// A message with a change whose answer has not come is in the conversation: its entry tells whether the change took,
	/// unless it came so cut that the old words would come the same; then the answer tells, or the whole entry.
	/// The caller takes the message out and writes both down together.
	private func settle(_ message: Pending, by entry: Entry) {
		guard let change = message.editing else { return }
		switch Pending.outcome(of: change.text, was: message.text, by: entry) {
		case .took: break
		case .notTaken: notTaken(message.submission, change)
		case .unknown:
			guard !editsUnsettled.contains(where: { $0.edit.id == change.id }) else { return }
			editsUnsettled.append(EditUnsettled(submission: message.submission, edit: change, entry: entry.id))
		}
	}

	/// The whole entries of changes the cut ones could not tell of, asked for once each while the session is followed;
	/// one not had now is asked for after the next follow.
	private func resolveUnsettled() {
		guard isCurrent, !isAsking else { return }
		for unsettled in editsUnsettled where !resolving.contains(unsettled.edit.id) {
			resolving.insert(unsettled.edit.id)
			Task {
				defer { resolving.remove(unsettled.edit.id) }
				guard let whole = try? await whole(unsettled.entry) else { return }
				finish(unsettled.edit.id, givesBack: whole.text != unsettled.edit.text)
			}
		}
	}

	/// The outcome of a change its entry could not tell of is known now.
	private func finish(_ change: UUID, givesBack: Bool) {
		guard let at = editsUnsettled.firstIndex(where: { $0.edit.id == change }) else { return }
		let unsettled = editsUnsettled.remove(at: at)
		if givesBack { notTaken(unsettled.submission, unsettled.edit) }
		save()
	}

	/// What went out before a break and was not answered may have arrived, and an older session cannot tell: the owner
	/// decides. The one on its way is answered all the same.
	private func settle() {
		for index in outbox.indices where outbox[index].sent && !outbox[index].isTaken && outbox[index].id != inFlight?.id {
			outbox[index].doubt()
		}
	}

	private func deliver() async {
		// While the PC asks the session, what an answer means for a message is not known: it goes once the session
		// answered itself (its snapshot delivers again).
		guard !isDelivering, !isAsking else { return }
		isDelivering = true
		again?.cancel()
		again = nil
		defer {
			(isDelivering, inFlight) = (false, nil)
			if !isSending { Task { await hasSent() } }
		}
		while isCurrent, let index = outbox.firstIndex(where: { $0.problem == nil && !$0.sent }) {
			// Nothing is sent that could not be noted under its conversation first.
			guard sessionId != nil else {
				for index in outbox.indices where outbox[index].problem == nil && !outbox[index].sent { outbox[index].waits = .starting }
				return
			}
			// Whether this try carries a number the session knows is kept with it: only then may it go again by itself.
			(outbox[index].sent, outbox[index].isNumbered, outbox[index].waits) = (true, knowsNumbers && !outbox[index].isCommand, nil)
			let message = outbox[index]
			let conversation = sessionId
			inFlight = (message.id, false, false)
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
			inFlight = (message.id, true, false)
			do {
				let images = message.images.map { Wire.ImageContent(data: $0.base64EncodedString(), mimeType: "image/jpeg") }
				// The terminal can show another conversation by the time it arrives. A message's number makes a repeat
				// safe: the PC takes it once. A command goes without one, as before. The answer is read in its place among
				// the frames: the status that lists what was taken comes before it.
				let numbered = message.isCommand ? nil : message.submission
				try await connection.call(
					Wire.Command.Prompt(message: message.text, images: images.isEmpty ? nil : images, streamingBehavior: .steer, sessionId: conversation, submission: numbered),
					in: pid
				) { [weak self] answer in self?.answered(message, answer) }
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
