import Foundation
import Observation
import OmpRpc

/// One open session: its conversation, which the shared core keeps and acts on (`conversation`), as the views read it,
/// and what the app adds to it: the turns it shows, and where the session is on screen.
@MainActor @Observable
public final class Session {
	/// The conversation and the ways to act on it: what comes, what is sent, what waits and what is kept.
	public let conversation: Conversation
	@ObservationIgnored let platform: SessionPlatform
	/// It is on screen, and kept open.
	var isOnScreen = false
	/// The folder it works in, as the list said: with its process, it names what was written before it knew its
	/// conversation.
	var folder: String? {
		didSet { if folder != oldValue { conversation.setFolder(folder) } }
	}
	/// The turns built so far, by id, with the revision of the core's turn they were built from.
	@ObservationIgnored private var built: [String: (revision: Int, turn: Turn)] = [:]
	/// The turns as last read, and the revision of the core's turns they are of.
	@ObservationIgnored private var shown: (revision: Int, turns: [Turn])?

	/// The process it runs in, which changes when it is resumed.
	public var pid: Int { Int(conversation.pid) }
	public var sessionId: String? { conversation.sessionId }
	public var entries: [Entry] { conversation.entries }
	/// Older entries precede the first one.
	public var hasMore: Bool { conversation.hasMore }
	public var status: FollowStatus { conversation.status }
	/// The reply being written; its saved entry takes its place.
	public var reply: Reply? { conversation.reply }
	public var tools: [String: RunningTool] { conversation.tools }
	/// Things to know that no entry keeps, newest last.
	public var notices: [Notice] { conversation.notices }
	/// Messages of ours the conversation does not show yet, oldest first.
	public var outbox: [Pending] { conversation.outbox }
	/// Shows the conversation as it is now, not only as the app last saw it.
	public var isCurrent: Bool { conversation.isCurrent }
	public var hasEnded: Bool { conversation.state.hasEnded }
	/// The computer answered from the session's file and asks the session meanwhile (CONTRACT 3d): the conversation
	/// shows, the user can write, and nothing is concluded of messages on their way until the session itself answers.
	public var isAsking: Bool { conversation.isAsking }
	/// Words of changes that did not take, and of messages taken back, for the message field they came from: given back
	/// once, then `forgetEditNotTaken`.
	public var editsNotTaken: [NotTaken] { conversation.editsNotTaken }
	/// The session's own process changes a waiting message where it stands, and takes one out of its line, by number.
	public var canEditWaiting: Bool { conversation.state.canEditWaiting }
	public var canRemoveWaiting: Bool { conversation.state.canRemoveWaiting }

	/// What the conversation shows, where the core says each turn stands: a turn is built again only when it changed. The
	/// running reply is not in it, so a new word redraws only that.
	public var turns: [Turn] {
		let places = conversation.turns
		if let shown, shown.revision == conversation.turnsRevision { return shown.turns }
		let entries = conversation.entries
		var next: [String: (revision: Int, turn: Turn)] = [:]
		let turns = places.map { place in
			let kept = built[place.bounds.id].flatMap { $0.revision == place.revision ? $0.turn : nil }
			let turn = kept ?? Turn.turn(at: place.bounds, of: entries)
			next[place.bounds.id] = (place.revision, turn)
			return turn
		}
		(built, shown) = (next, (conversation.turnsRevision, turns))
		return turns
	}
	/// Another one with each change of the turns, to know them the same without comparing them.
	public var version: Int { conversation.turnsRevision }

	/// The numbers of the messages the conversation shows, those that wait in it and those it has: a line of what waits
	/// need not show them again. Which it has is the core's to say.
	public var shownNumbers: Set<String> { Set(conversation.outbox.map(\.id)).union(conversation.numbersHad) }

	/// Opened again after it was let go, in the process that has its conversation now: what the last one refused is over.
	func goesOn(in pid: Int) { conversation.goesOn(in: Int64(pid)) }

	init(pid: Int, sessionId: String?, connection: Connection, copy: LocalCopy) {
		platform = SessionPlatform(connection: connection, copy: copy)
		conversation = Conversation(pid: Int64(pid), sessionId: sessionId, found: sessionId.map(copy.found) ?? .nothing, platform: platform)
	}

	/// One entry with everything a page leaves out.
	public func whole(_ entry: String) async throws -> Entry {
		try await Self.read(try await run(Wire.Command.GetEntry(entryId: entry)).entry)
	}

	/// What an agent wrote after `byte` of its transcript, and where to go on.
	public func transcript(of agent: String, from byte: Int) async throws -> (entries: [Entry], next: Int, reset: Bool) {
		let page = try await run(Wire.Command.GetSubagentMessages(subagentId: agent, fromByte: byte, compact: true))
		var entries: [Entry] = []
		for entry in page.entries { entries.append(try await Self.read(entry)) }
		return (entries, page.nextByte, page.reset)
	}

	/// An entry as the core reads those of the conversation; a whole one can have megabytes.
	@concurrent private nonisolated static func read(_ json: [String: JSONValue]) async throws -> Entry {
		try readEntry(json: try JSONEncoder().encode(json))
	}

	/// A command the core has no rule for, such as a question's answer or a change of model.
	public func run<Command: WireCommand>(_ command: Command) async throws -> Command.Response {
		try await platform.connection.call(command, in: pid)
	}

	// MARK: What the user does, which the core decides

	/// Sends a message, now or as soon as the computer can be reached; while the session works, it steers it.
	/// - Parameter isComposed: the composer's own message, which holds the draft of before a restart if it took one; a
	///   command of a button does not.
	public func send(_ text: String, images: [Data] = [], isComposed: Bool = false) {
		conversation.send(text, images: images, isComposed: isComposed)
	}

	public func discard(_ message: Pending.ID) { conversation.discard(message) }
	public func retry(_ message: Pending.ID) { conversation.retry(message) }

	/// This message of ours waits in the computer's line and can be changed there now.
	public func canEdit(_ submission: String) -> Bool { conversation.canEdit(submission) }
	/// This message of ours waits in the computer's line and can be taken out of it now.
	public func canTakeBack(_ submission: String) -> Bool { conversation.canTakeBack(submission) }

	/// Changes a message of ours that waits in the computer's line, where it stands (CONTRACT 3e). True once it is
	/// changed; false when the agent has it already: the new words come back in `editsNotTaken`, never sent by
	/// themselves. Throws why when it cannot go, or when its answer was lost: the message's entry tells then.
	/// - Parameter images: none keeps its pictures, an empty list takes them away, a list puts these in their place.
	public func edit(_ submission: String, to text: String, images: [Data]? = nil) async throws -> Bool {
		try await conversation.edit(submission, to: text, images: images).value()
	}

	/// Takes a message of ours out of the computer's line by its number (CONTRACT 3e): true once it is out, its words and
	/// pictures in `editsNotTaken`; false when the agent has it already, whose entry comes.
	public func takeBack(_ submission: String) async throws -> Bool {
		try await conversation.takeBack(submission).value()
	}

	/// The view gave the words of a change that did not take back to the user.
	public func forgetEditNotTaken(_ submission: String) { conversation.gaveBack(submission) }

	/// Loads the page above the first entry; throws why it did not come.
	public func loadOlder() async throws { _ = try await conversation.loadOlder().value() }

	/// The draft of before a restart, for the composer, once. Its note stays on disk until `settleDraft()`: until it is
	/// sent or let go, a quit does not lose it.
	public func takeDraft() -> (text: String, images: [Data])? {
		conversation.takeDraft().map { ($0.text, $0.images.map(\.data)) }
	}

	/// The draft of before a restart was let go: the user emptied it.
	public func settleDraft() { conversation.settleDraft() }
}

extension Outcome {
	/// Whether it went; why not, as the computer or the core says it.
	func value() throws -> Bool {
		switch self {
		case .done(let value): return value
		case .failed(let why): throw LinkError.refused(why)
		}
	}
}

/// What the shared core asks of the app for one session: its files, kept by `LocalCopy`, and its calls, carried by the
/// connection in their place among the session's frames.
@MainActor final class SessionPlatform: ConversationPlatform {
	let connection: Connection
	let copy: LocalCopy
	/// Whether it may be followed now: the one rule of following is `Remote`'s. A follow that may not go now goes when the
	/// list or the proof lets it, and sets no wait.
	var mayFollow: () -> Bool = { false }
	/// The calls on their way to the connection, one after another in the order the core made them.
	private var sending: Task<Void, Never>?
	/// How a follow that went ended: its answer is handed to the core, or it broke off on the way. `Remote` notes the
	/// one and decides whether the next waits after the other.
	var followEnded: (_ answered: Bool) -> Void = { _ in }
	/// A follow the core asked for is on its way, until it ended.
	private(set) var isFollowing = false
	#if DEBUG
		/// What a made-up session answers a command, the hub's message with it: the demo's.
		var demoAnswer: (_ command: Data) -> Data? = { _ in nil }
	#endif

	init(connection: Connection, copy: LocalCopy) {
		self.connection = connection
		self.copy = copy
	}

	func save(_ bytes: Data, of conversation: String, written: @escaping @MainActor @Sendable (String?) -> Void) { copy.save(bytes, of: conversation, written: written) }
	func open(_ conversation: String) -> Found { copy.found(conversation) }
	func note(_ bytes: Data, of pid: Int64) { copy.note(bytes, of: Int(pid)) }
	func forgetNote(of pid: Int64) { copy.removeNote(of: Int(pid)) }

	func call(_ command: Data, in pid: Int64, opens: Bool, answer: @escaping @MainActor (CallAnswer) -> Void) {
		#if DEBUG
			if let message = demoAnswer(command) { return answer(.answered(message: message)) }
		#endif
		guard !opens || mayFollow() else { return answer(.disconnected) }
		if opens { isFollowing = true }
		let ended: @MainActor @Sendable (Result<Data, any Error>) -> Void = { [weak self] result in
			// Whatever kept the answer away, the core hears only that it is not there.
			let message = try? result.get()
			answer(message.map { .answered(message: $0) } ?? .disconnected)
			if opens {
				self?.isFollowing = false
				self?.followEnded(message != nil)
			}
		}
		sending = Task { [connection, sending] in
			await sending?.value
			await connection.call(command, in: Int(pid), opens: opens, answer: ended)
		}
	}
}
