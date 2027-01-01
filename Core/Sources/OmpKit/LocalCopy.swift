import Foundation
import Synchronization
import os

/// What the phone keeps to open full and to read without a connection: the copies the shared core makes of its
/// conversations and of what was written before a session knew its conversation, as their bytes, and the app's own
/// lists. iOS encrypts the files while the phone is locked, and they are in no backup.
struct LocalCopy: Sendable {
	private static let conversations = 30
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
	private static let unwritten = Mutex<[URL: (save: UUID, bytes: Data)]>([:])

	/// Returns once everything saved so far was written, or could not be. Someone waits for it, so what is saved
	/// before goes as fast.
	func flush() async { await withCheckedContinuation { done in Self.writes.async(qos: .userInitiated, flags: .enforceQoS) { done.resume() } } }

	/// The conversations with messages kept to send, written down or not yet, each by the name of its file.
	@concurrent func waiting() async -> Set<String> {
		let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
		var waiting = Set(files.filter { file in
			guard file.lastPathComponent.hasPrefix("c-"), let bytes = try? Data(contentsOf: file) else { return false }
			return (held(copy: bytes)?.messages ?? 0) > 0
		}.map(\.lastPathComponent))
		for (file, (_, bytes)) in Self.unwritten.withLock({ $0 }) where file.deletingLastPathComponent() == folder {
			if (held(copy: bytes)?.messages ?? 0) > 0 { waiting.insert(file.lastPathComponent) } else { waiting.remove(file.lastPathComponent) }
		}
		return waiting
	}

	/// The name of the file a conversation is kept in.
	func name(of sessionId: String) -> String { file(of: sessionId).lastPathComponent }

	/// The file a conversation is kept in.
	func file(of sessionId: String) -> URL { file("c-\(sessionId)") }

	/// The core's note of a process that did not know its conversation yet, in place of the one before.
	func note(_ bytes: Data, of pid: Int) {
		let file = file("starting-\(pid)")
		Self.writes.async {
			do { try write(bytes, to: file) } catch { Logger(subsystem: "omp", category: "copy").error("Not noted: \(error)") }
		}
	}

	/// The notes kept before a restart: their bytes, for the core, and what they hold.
	func startingNotes() -> [Kept] {
		let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
		return files.filter { $0.lastPathComponent.hasPrefix("starting-") }.compactMap { file in
			guard let bytes = try? Data(contentsOf: file), let note = readNote(bytes: bytes) else { return nil }
			return Kept(bytes: bytes, note: note)
		}
	}

	/// A note kept before a restart, as the core reads it.
	struct Kept: Hashable, Sendable {
		var bytes: Data
		var note: StartingNote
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
	/// The sessions as the list has them, in JSON (`Listing.sessions`): kept as they are, not written out again.
	func save(sessions: Data) { keep(bytes: sessions, as: "sessions") }
	func seen() -> [String: Double] { read("seen") ?? [:] }
	func save(seen: [String: Double]) { keep(seen, as: "seen") }
	/// Seconds from opening the app until the PC's list was here, the last ones.
	func returns() -> [Double] { read("returns") ?? [] }
	func save(returns: [Double]) { keep(returns, as: "returns") }
	/// When the list and each conversation were live last.
	func asOf() -> Remote.AsOf? { read("as-of") }
	/// The user's tmux keys as they were read last.
	func tmuxKeys() -> Bindings? { read("tmux-keys") }
	func save(tmuxKeys: Bindings) { keep(tmuxKeys, as: "tmux-keys") }
	func save(asOf: Remote.AsOf) { keep(asOf, as: "as-of") }
	/// The copy of a conversation as it was saved last, also while that is still being written. One the lock keeps
	/// closed is there, and cannot be read now.
	func found(_ sessionId: String) -> Found {
		let file = file(of: sessionId)
		if let bytes = Self.unwritten.withLock({ $0[file]?.bytes }) { return .bytes(bytes) }
		guard FileManager.default.fileExists(atPath: file.path) else { return .nothing }
		return (try? Data(contentsOf: file)).map(Found.bytes) ?? .unreadable
	}

	/// Keeps `bytes` as the copy of a conversation, the core's, from now: reads give them at once, also while they are
	/// written and after a write failed, and `flush` returns once they are written. `written` tells, on the main actor,
	/// nil once they are on disk, or why they are not.
	func save(_ bytes: Data, of sessionId: String, written: @escaping @MainActor @Sendable (String?) -> Void) {
		let (file, save) = (file(of: sessionId), UUID())
		Self.unwritten.withLock { $0[file] = (save, bytes) }
		Self.writes.async {
			var why: String?
			do {
				try write(bytes, to: file)
				Self.unwritten.withLock { if $0[file]?.save == save { $0[file] = nil } }
			} catch {
				why = error.localizedDescription
			}
			prune()
			DispatchQueue.main.async { [why] in MainActor.assumeIsolated { written(why) } }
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

	private func keep(bytes: Data, as name: String) {
		Self.writes.async {
			do { try write(bytes, to: file(name)) } catch { Logger(subsystem: "omp", category: "copy").error("Not saved: \(error)") }
		}
	}

	private func write(_ value: some Encodable, as name: String) throws {
		try write(JSONEncoder().encode(value), to: file(name))
	}

	private func write(_ bytes: Data, to file: URL) throws {
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		#if canImport(Darwin)
			// It is in no backup; Linux has none to keep it out of. A mark for the backup does not hold a message back.
			var folder = folder
			var values = URLResourceValues()
			values.isExcludedFromBackup = true
			try? folder.setResourceValues(values)
		#endif
		try bytes.write(to: file, options: Self.protection)
	}

	private func prune() {
		let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
		let old = files.filter { $0.lastPathComponent.hasPrefix("c-") }
			.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) }
			.sorted { $0.1 > $1.1 }.dropFirst(Self.conversations)
		for (file, _) in old {
			// What was written and not sent yet, and words to give back, are nowhere else: one that holds them stays, and so
			// do one that cannot be read and one whose newest state is not written yet.
			guard Self.unwritten.withLock({ $0[file] == nil }), let bytes = try? Data(contentsOf: file), held(copy: bytes) == Held(messages: 0, words: 0)
			else { continue }
			try? FileManager.default.removeItem(at: file)
		}
	}
}
