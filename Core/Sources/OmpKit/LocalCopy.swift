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
	private static let unwritten = Mutex<[URL: (save: UUID, conversation: Conversation)]>([:])

	/// Returns once everything saved so far is on disk. Someone waits for it, so what is saved before goes as fast.
	func flush() async { await withCheckedContinuation { done in Self.writes.async(qos: .userInitiated, flags: .enforceQoS) { done.resume() } } }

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
	func save(_ sessions: [HubSession]) { Self.writes.async { write(sessions, as: "sessions") } }
	func seen() -> [String: Double] { read("seen") ?? [:] }
	func save(seen: [String: Double]) { Self.writes.async { write(seen, as: "seen") } }
	/// Seconds from opening the app until the PC's list was here, the last ones.
	func returns() -> [Double] { read("returns") ?? [] }
	func save(returns: [Double]) { Self.writes.async { write(returns, as: "returns") } }
	/// As it was saved last, also while that is still being written.
	func conversation(_ sessionId: String) -> Conversation? {
		let name = "c-\(sessionId)"
		return Self.unwritten.withLock { $0[file(name)]?.conversation } ?? read(name)
	}
	/// There is a copy, and it cannot be read now: iOS keeps the files closed while the phone is locked.
	func isClosed(_ sessionId: String) -> Bool {
		let file = file("c-\(sessionId)")
		return FileManager.default.fileExists(atPath: file.path) && (try? Data(contentsOf: file)) == nil
	}

	func save(_ conversation: Conversation, of sessionId: String) {
		var short = conversation
		if short.entries.count > Self.entries {
			short.entries.removeFirst(short.entries.count - Self.entries)
			short.hasMore = true
		}
		let name = "c-\(sessionId)"
		let save = UUID()
		Self.unwritten.withLock { [short] in $0[file(name)] = (save, short) }
		Self.writes.async { [short] in
			write(short, as: name)
			Self.unwritten.withLock { if $0[file(name)]?.save == save { $0[file(name)] = nil } }
			prune()
		}
	}

	/// Reports on crashes belong to this PC like all else here, and go with it.
	func keep(report: String) { Self.writes.async { write(report, as: "report-\(UUID().uuidString)") } }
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

	private func write(_ value: some Encodable, as name: String) {
		var folder = folder
		try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		var values = URLResourceValues()
		values.isExcludedFromBackup = true
		try? folder.setResourceValues(values)
		guard let data = try? JSONEncoder().encode(value) else { return }
		do { try data.write(to: file(name), options: Self.protection) } catch { Logger(subsystem: "omp", category: "copy").error("Not saved: \(error)") }
	}

	private func prune() {
		let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
		let old = files.filter { $0.lastPathComponent.hasPrefix("c-") }
			.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) }
			.sorted { $0.1 > $1.1 }.dropFirst(Self.conversations)
		for (file, _) in old {
			// What was written and not sent yet is nowhere else, so one that cannot be read stays.
			guard let data = try? Data(contentsOf: file), let kept = try? JSONDecoder().decode(Conversation.self, from: data), kept.outbox.isEmpty else { continue }
			try? FileManager.default.removeItem(at: file)
		}
	}
}

/// A message the PC has not confirmed yet.
public struct Pending: Codable, Hashable, Sendable, Identifiable {
	public var id = UUID()
	public var text: String
	/// JPEG.
	public var images: [Data] = []
	/// It went out, but the connection was lost before the answer.
	var sent = false
	public var problem: String?

	/// Nothing tells whether it has arrived, so the owner decides.
	mutating func doubt() {
		sent = false
		problem = "The connection broke off while it was sent. It may have arrived."
	}
}
