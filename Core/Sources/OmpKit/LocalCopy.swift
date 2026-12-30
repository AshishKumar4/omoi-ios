import Foundation
import Synchronization
import os

/// What the phone keeps to open full and to read without a connection. iOS encrypts the files while the phone is
/// locked, and they are in no backup.
struct LocalCopy: Sendable {
	struct Conversation: Codable, Sendable {
		var entries: [Entry]
		var hasMore: Bool
		/// The last line of the transcript it goes up to; without it the PC sends the conversation anew.
		var leaf: String?
		var outbox: [Pending]
		/// The entry the app knew last before a break whose history is not read yet: until it is, nothing waiting is taken
		/// for taken back or for never arrived, also after a restart.
		var gap: String?
		/// Changes of waiting messages that did not take, until the user has their words back.
		var editsNotTaken: [Session.EditNotTaken]?
		/// Changes whose message came in so cut that it could not tell whether they took, until it is known.
		var editsUnsettled: [Session.EditUnsettled]?
	}

	private static let conversations = 30
	private static let entries = 80
	/// Encrypted while the phone is locked, and still writable then: the last save comes as the phone locks.
	private static let protection: Data.WritingOptions = {
		#if os(iOS)
			[.atomic, .completeFileProtectionUnlessOpen]
		#else
			.atomic
		#endif
	}()
	private let folder: URL
	/// One write after another: an older state never lands on a newer one.
	private static let writes = DispatchQueue(label: "omp.local-copy", qos: .utility)
	/// What was saved last of each conversation and is not on disk yet, or could not be written. It is what reads give.
	private static let unwritten = Mutex<[URL: (save: UUID, conversation: Conversation)]>([:])
	/// Why the last write of a conversation failed, for as long as no later one worked: its file holds an older state.
	private static let failed = Mutex<[URL: String]>([:])

	/// Returns once everything saved so far was written, or could not be. Someone waits for it, so what is saved
	/// before goes as fast.
	func flush() async { await withCheckedContinuation { done in Self.writes.async(qos: .userInitiated, flags: .enforceQoS) { done.resume() } } }

	/// Returns once the conversation as saved so far is on disk; throws why it is not.
	func flush(_ sessionId: String) async throws {
		await flush()
		if let reason = Self.failed.withLock({ $0[file(of: sessionId)] }) { throw NotWritten(reason: reason) }
	}

	struct NotWritten: LocalizedError {
		var reason: String
		var errorDescription: String? { reason }
	}

	/// The conversations with something kept to send, written down or not yet, each by the name of its file.
	@concurrent func waiting() async -> Set<String> {
		struct Outbox: Decodable { var outbox: [Pending] }
		let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
		var waiting = Set(files.filter { file in
			guard file.lastPathComponent.hasPrefix("c-"), let data = try? Data(contentsOf: file) else { return false }
			return (try? JSONDecoder().decode(Outbox.self, from: data))?.outbox.isEmpty == false
		}.map(\.lastPathComponent))
		for (file, (_, conversation)) in Self.unwritten.withLock({ $0 }) where file.deletingLastPathComponent() == folder {
			if conversation.outbox.isEmpty { waiting.remove(file.lastPathComponent) } else { waiting.insert(file.lastPathComponent) }
		}
		return waiting
	}

	/// The name of the file a conversation is kept in.
	func name(of sessionId: String) -> String { file(of: sessionId).lastPathComponent }

	/// The file a conversation is kept in.
	func file(of sessionId: String) -> URL { file("c-\(sessionId)") }

	/// Notes it, or lets it go once nothing is in it.
	func note(_ note: StartingNote) {
		let name = "starting-\(note.pid)"
		guard !note.messages.isEmpty else { return removeNote(of: note.pid) }
		keep(note, as: name)
	}

	func startingNotes() -> [StartingNote] {
		let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
		return files.map { $0.deletingPathExtension().lastPathComponent }.filter { $0.hasPrefix("starting-") }.compactMap { read($0) }
	}

	func removeNote(of pid: Int) {
		let file = file("starting-\(pid)")
		Self.writes.async { try? FileManager.default.removeItem(at: file) }
	}

	/// - Parameter id: names the computer, in a way that stays the same from one start to the next.
	init(id: String) {
		#if os(macOS)
			// Without a sandbox the folder is that of every app of the user.
			let base = URL.applicationSupportDirectory.appending(path: Bundle.main.bundleIdentifier ?? "Omoi", directoryHint: .isDirectory)
		#else
			let base = URL.applicationSupportDirectory
		#endif
		folder = base.appending(path: "copy-\(id)", directoryHint: .isDirectory)
	}

	init(of pc: PairedPC) { self.init(id: pc.device) }

	func sessions() -> [HubSession] { read("sessions") ?? [] }
	func save(_ sessions: [HubSession]) { keep(sessions, as: "sessions") }
	func seen() -> [String: Double] { read("seen") ?? [:] }
	func save(seen: [String: Double]) { keep(seen, as: "seen") }
	/// Seconds from opening the app until the PC's list was here, the last ones.
	func returns() -> [Double] { read("returns") ?? [] }
	func save(returns: [Double]) { keep(returns, as: "returns") }
	/// As it was saved last, also while that is still being written.
	func conversation(_ sessionId: String) -> Conversation? {
		Self.unwritten.withLock { $0[file(of: sessionId)]?.conversation } ?? read("c-\(sessionId)")
	}
	/// There is a copy, and it cannot be read now: iOS keeps the files closed while the phone is locked.
	func isClosed(_ sessionId: String) -> Bool {
		let file = file("c-\(sessionId)")
		return FileManager.default.fileExists(atPath: file.path) && (try? Data(contentsOf: file)) == nil
	}

	/// - Parameter settling: the process whose starting note this conversation holds now; it goes once this is written.
	func save(_ conversation: Conversation, of sessionId: String, settling pid: Int? = nil) {
		var short = conversation
		if short.entries.count > Self.entries {
			short.entries.removeFirst(short.entries.count - Self.entries)
			short.hasMore = true
		}
		let (name, file, save) = ("c-\(sessionId)", file(of: sessionId), UUID())
		Self.unwritten.withLock { [short] in $0[file] = (save, short) }
		Self.writes.async { [short] in
			do {
				try write(short, as: name)
				Self.failed.withLock { $0[file] = nil }
				Self.unwritten.withLock { if $0[file]?.save == save { $0[file] = nil } }
				if let pid { try? FileManager.default.removeItem(at: self.file("starting-\(pid)")) }
			} catch {
				// It stays what reads give, and the next save writes it again.
				Self.failed.withLock { $0[file] = error.localizedDescription }
			}
			prune()
		}
	}

	/// Reports on crashes belong to this PC like all else here, and go with it.
	func keep(report: String) { keep(report, as: "report-\(UUID().uuidString)") }
	func reports() -> [(name: String, text: String)] {
		let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
		return files.map { $0.deletingPathExtension().lastPathComponent }.filter { $0.hasPrefix("report-") }.compactMap { name in read(name).map { (name, $0) } }
	}
	func removeReport(_ name: String) { Self.writes.async { try? FileManager.default.removeItem(at: file(name)) } }

	func remove() { Self.writes.sync { try? FileManager.default.removeItem(at: folder) } }

	private func file(_ name: String) -> URL {
		// A session id comes from the PC; keep it a plain file name.
		folder.appending(path: name.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } + ".json")
	}

	private func read<Value: Decodable>(_ name: String) -> Value? {
		(try? Data(contentsOf: file(name))).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
	}

	/// Writes what is only kept to open faster: without it, the app asks the computer again.
	private func keep(_ value: some Encodable & Sendable, as name: String) {
		Self.writes.async {
			do { try write(value, as: name) } catch { Logger(subsystem: "omp", category: "copy").error("Not saved: \(error)") }
		}
	}

	private func write(_ value: some Encodable, as name: String) throws {
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		#if canImport(Darwin)
			// It is in no backup; Linux has none to keep it out of. A mark for the backup does not hold a message back.
			var folder = folder
			var values = URLResourceValues()
			values.isExcludedFromBackup = true
			try? folder.setResourceValues(values)
		#endif
		try JSONEncoder().encode(value).write(to: file(name), options: Self.protection)
	}

	private func prune() {
		let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
		let old = files.filter { $0.lastPathComponent.hasPrefix("c-") }
			.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) }
			.sorted { $0.1 > $1.1 }.dropFirst(Self.conversations)
		for (file, _) in old {
			// What was written and not sent yet is nowhere else, nor are words still to be given back to the user: one that
			// cannot be read stays, and so does one whose newest state is not written yet.
			guard Self.unwritten.withLock({ $0[file] == nil }), let data = try? Data(contentsOf: file),
				let kept = try? JSONDecoder().decode(Conversation.self, from: data), kept.outbox.isEmpty, kept.editsNotTaken?.isEmpty != false,
				kept.editsUnsettled?.isEmpty != false
			else { continue }
			try? FileManager.default.removeItem(at: file)
		}
	}
}

/// What was written for a session that did not know its conversation yet: kept by its process and folder, it comes back
/// after a restart only as a draft, since the process may hold another conversation by then.
public struct StartingNote: Codable, Hashable, Sendable {
	public var pid: Int
	public var folder: String?
	public var messages: [Pending]

	/// What the user wrote, as one text.
	public var text: String { messages.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n\n") }
}

/// A message the conversation does not show yet.
public struct Pending: Codable, Hashable, Sendable, Identifiable {
	/// Also its number for the PC (`submission`): made once, the same for every try.
	public var id = UUID()
	public var text: String
	/// JPEG.
	public var images: [Data] = []
	/// It went out, and may have arrived.
	var sent = false
	/// The last try carried its number to a session that knows numbers: the PC takes it once, so it may go again by itself.
	/// One that did not (an older omp, or a copy of an app before numbers) never does: the owner decides.
	var isNumbered = false
	public var problem: String?
	/// Why it waits, and goes by itself once that is over.
	public internal(set) var waits: Waits?

	public enum Waits: Hashable, Sendable {
		/// The app could not write down that it goes out.
		case unwritten(String)
		/// The session does not know its conversation yet, so nothing can be noted under it.
		case starting

		/// What the user reads after "Not sent yet:".
		public var sentence: String {
			switch self {
			case .unwritten(let reason): "it could not be saved (\(reason)). It goes once it can."
			case .starting: "this session is still starting."
			}
		}
	}
	/// The PC took it, and has not written it down yet: a session that has to compact first, or is slow to begin, writes
	/// it down much later.
	public internal(set) var isTaken = false
	/// The PC told of it among what it took (`taken`). Gone from there without its entry, it was taken back at the
	/// terminal.
	var isListed = false
	/// Taken back at the terminal: it goes again only when the user says so.
	public internal(set) var isTakenBack = false
	/// Nothing tells whether it arrived: it goes again only when the user says so.
	public internal(set) var isInDoubt = false
	/// In an older session: a user message came after it was taken, which may be this one in other words. The agent's
	/// answer after it tells that it is in the conversation.
	var isFollowed = false
	/// A change of it that went to the PC and whose outcome is not known yet: kept on disk until it is (CONTRACT 3e).
	public internal(set) var editing: Edit?
	/// It went out before a break whose history is not all read yet: until it is, nothing is concluded of it.
	var isBeforeGap = false
	/// The user takes it back, and the PC's answer has not come: a status without it tells nothing yet. Not on disk: after
	/// a restart, one the PC took out is "taken back" with its words, as at the terminal.
	var isTakingBack = false

	/// New words, and pictures where they change: none keeps them, an empty list takes them away.
	public struct Edit: Codable, Hashable, Sendable {
		/// This change among the others of the same message: an answer settles its own only.
		public let id: UUID
		public var text: String
		public var images: [Data]?

		public init(text: String, images: [Data]?) {
			(id, self.text, self.images) = (UUID(), text, images)
		}

		/// One kept before changes had their own number gets one now.
		public init(from decoder: any Decoder) throws {
			let values = try decoder.container(keyedBy: CodingKeys.self)
			id = try values.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
			text = try values.decode(String.self, forKey: .text)
			images = try values.decodeIfPresent([Data].self, forKey: .images)
		}
	}

	/// What a message's entry tells of a change of it.
	enum Outcome { case took, notTaken, unknown }

	/// The PC sends a long message's start only, and how much it left out: where the old words and the new would both
	/// come so, the entry tells nothing of the change.
	static func outcome(of change: String, was old: String, by entry: Entry) -> Outcome {
		guard entry.blocks.contains(where: { $0.type == "text" && ($0.elided ?? 0) > 0 }) else { return entry.text == change ? .took : .notTaken }
		guard says(change, entry) else { return .notTaken }
		return says(old, entry) ? .unknown : .took
	}

	/// What the PC said of it is kept, each part as it comes: after a restart only what it never had goes again by itself.
	/// Why it waits, and what the conversation showed of an older session's, are only true while the app runs.
	private enum CodingKeys: String, CodingKey { case id, text, images, sent, isNumbered, problem, isTaken, isListed, isTakenBack, isInDoubt, editing, isBeforeGap }

	public init(text: String, images: [Data] = []) {
		self.text = text
		self.images = images
	}

	/// Copies written before a field was there have none of it.
	public init(from decoder: any Decoder) throws {
		let values = try decoder.container(keyedBy: CodingKeys.self)
		id = try values.decode(UUID.self, forKey: .id)
		text = try values.decode(String.self, forKey: .text)
		images = try values.decodeIfPresent([Data].self, forKey: .images) ?? []
		sent = try values.decodeIfPresent(Bool.self, forKey: .sent) ?? false
		isNumbered = try values.decodeIfPresent(Bool.self, forKey: .isNumbered) ?? false
		problem = try values.decodeIfPresent(String.self, forKey: .problem)
		isTaken = try values.decodeIfPresent(Bool.self, forKey: .isTaken) ?? false
		isListed = try values.decodeIfPresent(Bool.self, forKey: .isListed) ?? false
		isTakenBack = try values.decodeIfPresent(Bool.self, forKey: .isTakenBack) ?? false
		isInDoubt = try values.decodeIfPresent(Bool.self, forKey: .isInDoubt) ?? false
		editing = try values.decodeIfPresent(Edit.self, forKey: .editing)
		isBeforeGap = try values.decodeIfPresent(Bool.self, forKey: .isBeforeGap) ?? false
	}

	/// Its number for the PC.
	public var submission: String { id.uuidString }
	/// A command, a template or a skill, also one asked for within the text: it goes without a number, and leaves no
	/// trace by one (CONTRACT 3c).
	var isCommand: Bool { text.hasPrefix("/") || text.contains("/skill:") }

	/// The owner decides whether it goes again: "Send again", not "Try again".
	public var asks: Bool { isTakenBack || isInDoubt }

	/// Nothing tells whether it has arrived, so the owner decides.
	mutating func doubt(_ why: String = "The connection broke off while it was sent. It may have arrived.") {
		(sent, isTaken, isListed, isFollowed, isInDoubt) = (false, false, false, false, true)
		problem = why
	}

	/// The words and pictures of a user entry are this message's: the PC cuts long texts, and counts in UTF-16, so also
	/// within a character.
	func matches(_ words: String, cut left: Int, pictures: Int) -> Bool {
		guard images.count == pictures, !words.isEmpty || pictures > 0 else { return false }
		return Self.says(text, words, cut: left)
	}

	/// The words of an entry are `text`: the PC sends a long message's start only, and how much it left out.
	static func says(_ text: String, _ entry: Entry) -> Bool {
		says(text, entry.text, cut: entry.blocks.reduce(0) { $0 + ($1.type == "text" ? $1.elided ?? 0 : 0) })
	}

	private static func says(_ text: String, _ words: String, cut left: Int) -> Bool {
		text.utf16.starts(with: words.utf16) && text.utf16.count == words.utf16.count + left
	}

	/// Goes out again by itself: it is known not to be on the PC, or the PC takes it once only.
	mutating func again() {
		(sent, isTaken, isListed, isFollowed, isInDoubt, problem) = (false, false, false, false, false, nil)
	}

	/// It left what the PC took without coming into the conversation: the user took it back at the terminal. A change of
	/// it whose answer was lost is settled here: its words are the user's last on it, so they show, and they are what goes
	/// if it goes again.
	mutating func takenBack() {
		if let editing {
			text = editing.text
			if let pictures = editing.images { images = pictures }
			self.editing = nil
		}
		(sent, isTaken, isListed, isFollowed, isTakenBack) = (false, false, false, false, true)
		problem = "Taken back at the terminal."
	}

	/// The user asked for it to go again.
	mutating func retry() {
		(problem, isTakenBack, isInDoubt) = (nil, false, false)
	}
}
