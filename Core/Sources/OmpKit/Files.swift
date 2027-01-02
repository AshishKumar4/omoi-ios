import Foundation
import Observation
import OmoiCore
import Synchronization

/// The size and time of a file, as the computer tells them: what the app keeps with its bytes, to ask again only once
/// they changed.
public struct FileFacts: Codable, Hashable, Sendable {
	public var size: Int64
	/// Epoch milliseconds, with their fractions.
	public var mtime: Double

	public init(size: Int64, mtime: Double) { (self.size, self.mtime) = (size, mtime) }
}

/// The first `at` bytes of a file, and how the computer marked the file as they came.
public struct FileStart: Encodable, Hashable, Sendable {
	public var mark: String
	public var at: UInt64
}

/// A file or folder that is there, as the computer resolved it: the answer of `stat` for each path, and of `watch`.
public struct FileFound: Decodable, Hashable, Sendable {
	public var path: String
	/// `file`, `folder`, or `other`.
	public var kind: String
	public var size: Int64?
	public var mtime: Double?

	public var isFolder: Bool { kind == "folder" }
}

/// A file or folder the app watches, as the computer tells it: when it is watched, and whenever it changed since;
/// without a kind, nothing is there.
public struct FileChange: Decodable, Sendable {
	public var path: String
	public var kind: String?
	public var size: Int64?
	public var mtime: Double?

	/// Its size and time; none where nothing is.
	var stamp: FileStamp? { kind.map { _ in FileStamp(size: UInt64(max(0, size ?? 0)), mtime: mtime ?? 0) } }
}

/// One frame of a folder's list, as the computer sends it (`docs/remote-protocol.md`, Files).
struct ListPiece: Decodable {
	struct Entry: Decodable {
		var name: String
		var kind: String
		var size: Int64?
		var mtime: Double?
		var link: Bool?

		var entry: FileEntry {
			FileEntry(name: name, kind: kind == "folder" ? .folder : kind == "file" ? .file : .other, size: UInt64(max(0, size ?? 0)), mtime: mtime ?? 0, link: link == true)
		}
	}

	var path: String?
	var error: String?
	var entries: [Entry]?
	var more: Bool?
}

/// Where the app keeps the files it read of one computer: each whole, under a name of its own that ends as the file
/// does, so the system knows its kind; beside it the computer's facts of it, and the size and time of the copy as it was
/// written here, so that a copy changed or cut here is never taken for the computer's. Nothing here runs on the main
/// actor.
public struct FileCache: Sendable {
	let folder: URL

	init(folder: URL) { self.folder = folder }

	/// What is kept of the files of the computer the app knows as `copy`, by the machine the computer says it is, so that
	/// another computer reached by the same name never shows them; where it says none, of this connection alone.
	init(copy: String, machine: String?) {
		folder = Self.root(of: copy).appending(path: machine.map { Self.machine + Self.hash($0) } ?? Self.once + UUID().uuidString, directoryHint: .isDirectory)
	}

	/// The files kept of the computer the app knows as `copy`, of every machine it was.
	static func root(of copy: String) -> URL {
		let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
		return caches.appending(path: "Omoi files", directoryHint: .isDirectory).appending(path: copy, directoryHint: .isDirectory)
	}

	/// Copies of one connection alone, and those of one machine: the first go when the app starts again.
	private static let once = "connection-"
	private static let machine = "machine-"

	/// What was kept of single connections before, and copies kept by no machine, as the app starts: a file shown of one
	/// may be open until then.
	@concurrent static func removeOnce(of copy: String, but kept: FileCache) async {
		let entries = (try? FileManager.default.contentsOfDirectory(at: root(of: copy), includingPropertiesForKeys: nil)) ?? []
		for entry in entries where !entry.lastPathComponent.hasPrefix(machine) && entry.standardizedFileURL != kept.folder.standardizedFileURL {
			try? FileManager.default.removeItem(at: entry)
		}
	}

	/// All that is kept of the computer the app knows as `copy`: it forgets it.
	@concurrent static func remove(of copy: String) async { try? FileManager.default.removeItem(at: root(of: copy)) }

	/// FNV-1a: the same name on every start, unlike Swift's own hash.
	static func hash(_ text: String) -> String {
		var hash: UInt64 = 0xcbf2_9ce4_8422_2325
		for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
		return String(hash, radix: 16)
	}

	/// The copy of a file, by its path: the same path is always the same copy.
	public func url(of path: String) -> URL {
		let name = fileNameOf(path: path)
		return folder.appending(path: Self.hash(path) + "-" + (name.isEmpty ? "file" : name))
	}

	func meta(of file: URL) -> URL { file.appendingPathExtension("json") }

	/// The computer's facts of a copy, and the copy's own size and time as it was written here.
	private struct Kept: Codable {
		var size: Int64
		var mtime: Double
		var written: Double
	}

	/// The copy's own size and time.
	private static func written(_ file: URL) -> (size: Int64, time: Double)? {
		guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path), let size = attributes[.size] as? NSNumber,
			let time = attributes[.modificationDate] as? Date
		else { return nil }
		return (size.int64Value, time.timeIntervalSince1970)
	}

	/// The facts of the copy kept of `path`, while it is whole and as it was written here: one changed, cut or removed here
	/// has none, and is read again whole.
	func facts(of path: String) -> FileFacts? {
		let file = url(of: path)
		guard let data = try? Data(contentsOf: meta(of: file)), let kept = try? JSONDecoder().decode(Kept.self, from: data),
			let written = Self.written(file), written.size == kept.size, written.time == kept.written
		else { return nil }
		return FileFacts(size: kept.size, mtime: kept.mtime)
	}

	/// A new file to write a read into, beside the copies: it takes the copy's place once whole.
	func part() throws -> URL {
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		let part = folder.appending(path: ".part-" + UUID().uuidString)
		guard FileManager.default.createFile(atPath: part.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
		return part
	}

	/// What was written to `part` is the copy of `path` now, with its facts, in the copy's place at once: a view that
	/// reads the copy before reads it whole. Two reads of the same file that end together take turns.
	func publish(_ part: URL, facts: FileFacts, of path: String) throws -> URL {
		let file = url(of: path)
		try Self.publishing.withLock { _ in
			try? FileManager.default.removeItem(at: meta(of: file))
			guard rename(part.path, file.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
			guard let written = Self.written(file) else { throw CocoaError(.fileReadUnknown) }
			try JSONEncoder().encode(Kept(size: facts.size, mtime: facts.mtime, written: written.time)).write(to: meta(of: file), options: .atomic)
		}
		return file
	}

	private static let publishing = Mutex(())

	/// The first bytes of a copy, at most `bytes` of them.
	static func head(of file: URL, bytes: Int) throws -> Data {
		let handle = try FileHandle(forReadingFrom: file)
		defer { try? handle.close() }
		return try handle.read(upToCount: bytes) ?? Data()
	}

	/// A copy of the file at `url` for another program, named `name`, in a folder of its own: what that program changes
	/// stays in it, and never shows as the computer's.
	@concurrent public static func export(_ url: URL, as name: String) async throws -> URL {
		let folder = FileManager.default.temporaryDirectory.appending(path: "Omoi files out", directoryHint: .isDirectory).appending(path: UUID().uuidString, directoryHint: .isDirectory)
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		let copy = folder.appending(path: name.isEmpty ? "file" : name)
		try FileManager.default.copyItem(at: url, to: copy)
		return copy
	}
}

/// What came of a file so far, on disk: a read whose line broke goes on from it. Let go, it is gone.
private final class FileBegun: Sendable {
	/// Where the whole file will be kept: of one machine.
	let cache: FileCache
	let url: URL
	let fetch: FileFetch
	/// How large the file is, as its head told.
	let size: Int64

	init(_ fetch: FileFetch, of size: Int64, in cache: FileCache) throws { (self.cache, url, self.fetch, self.size) = (cache, try cache.part(), fetch, size) }

	deinit { try? FileManager.default.removeItem(at: url) }

	var start: FileStart? { fetch.part().map { FileStart(mark: $0.mark, at: $0.at) } }
}

/// A file of a computer as a view shows it: on its way, with how much came; whole, as the app's copy of it on disk and
/// its first bytes; a folder; or why not. It is watched from the start, and read again when the computer tells of a
/// change, also one told while it was read or while the computer was away. A read whose line breaks keeps what came, and
/// goes on from there once the computer is back. Its bytes go to disk as they come, off the main actor: however large the
/// file, the app holds only its first bytes.
@MainActor @Observable public final class FileRead {
	public enum State: Equatable, Sendable {
		case reading(have: Int64, size: Int64?)
		case whole
		/// A folder: it opens as one.
		case folder(String)
		case failed(String)
		case givenUp
	}

	/// The most of its first bytes a view shows: a text shows these, and says it shows only these.
	nonisolated public static let previewBytes = 1 << 20

	public private(set) var state = State.reading(have: 0, size: nil)
	/// The line broke while it was read: it goes on once the computer is back.
	public private(set) var isWaiting = false
	/// Where it is, as asked, and once the computer said so, links followed.
	public private(set) var path: String
	/// The app's copy of the whole file, for the system to show. What leaves the app is a copy of its own (`export`).
	public private(set) var url: URL?
	/// How large the file is.
	public private(set) var size: Int64 = 0
	/// Its first bytes, at most `previewBytes` of them: what a text shows, and what tells its kind.
	public private(set) var head: Data?
	/// Grows with each new state of its bytes: a view keeps the reader's place when only this changes.
	public private(set) var version = 0
	/// It was on the computer, and is gone: what shows is what it was.
	public private(set) var isGone = false
	/// Once the bytes came and were read again for a change: the read now is of a change, and shows no progress bar.
	public var isAgain: Bool { version > 0 }
	/// What shows is less than the file.
	public var isCut: Bool { Int64(head?.count ?? 0) < size }

	@ObservationIgnored private weak var remote: Remote?
	@ObservationIgnored private var task: Task<Void, Never>?
	@ObservationIgnored private var watching: FileWatch?
	/// What the computer told of it, against what shows: the core says when to read it again.
	@ObservationIgnored private let told = FileTold()
	/// Each read's number: what a read that was given up still says is not heard.
	@ObservationIgnored private var reads = 0
	@ObservationIgnored private let asked: String
	/// What came before the line broke.
	@ObservationIgnored private var begun: FileBegun?

	init(_ path: String, on remote: Remote) {
		(self.path, asked, self.remote) = (path, path, remote)
		watching = remote.watch(path) { [weak self] change, isAnswer in self?.heard(change, isAnswer: isAnswer) }
	}

	private func heard(_ change: FileChange, isAnswer: Bool) {
		isGone = change.kind == nil && url != nil
		let isNews = told.hear(stamp: change.stamp, isAnswer: isAnswer)
		// Whatever the computer says, it is back: a read that waits goes on. What the user gave up is not read again only
		// because of that.
		if isWaiting || isNews && !(isAnswer && state == .givenUp) { load() }
	}

	/// What a read comes to.
	private enum Fetched: Sendable {
		case whole(FetchedFile, URL, Data)
		case folder(String)
		case failed(String)
		/// The line broke: what came until then.
		case broken(FileBegun?)
		/// It was given up.
		case ended
	}

	/// Reads it, with what the app keeps: while its size and time hold, nothing comes again.
	func load() {
		guard let remote else { return }
		task?.cancel()
		// Another machine at the same address has files of its own.
		let begun = begun.flatMap { $0.cache.folder == remote.fileCache.folder ? $0 : nil }
		(self.begun, isWaiting) = (nil, false)
		if !isAgain { state = Self.reading(begun) }
		told.begin()
		reads += 1
		let (number, asked, cache, connection, reaches) = (reads, asked, remote.fileCache, remote.connection, remote.reaches)
		task = Task { [weak self] in
			#if DEBUG
				if let demo = remote.demoFile?(asked) {
					self?.apply(demo, in: cache)
					return
				}
			#endif
			let fetched = await Self.fetch(asked, begun: begun, cache: cache, from: connection) { [weak self] have, size in self?.came(have, of: size, in: number) }
			guard !Task.isCancelled, let self else { return }
			task = nil
			switch fetched {
			case .whole(let file, let url, let head): show(file, at: url, head: head)
			case .folder(let path):
				self.path = path
				state = .folder(path)
				_ = told.end(stamp: told.shown())
			case .failed(let why):
				// A change that did not take leaves what showed.
				if told.end(stamp: told.shown()) { return load() }
				state = url == nil ? .failed(why) : .whole
			case .broken(let begun):
				self.begun = begun
				let isNews = told.end(stamp: told.shown())
				// It came back before this was told. Else it answers its watch once it is, and the read goes on.
				if isNews || self.remote.map({ $0.reaches != reaches }) == true { return load() }
				(state, isWaiting) = url == nil ? (Self.reading(begun), true) : (.whole, false)
			case .ended:
				if told.end(stamp: told.shown()) { return load() }
				state = url == nil ? .givenUp : .whole
			}
		}
	}

	private static func reading(_ begun: FileBegun?) -> State {
		.reading(have: Int64(begun?.start?.at ?? 0), size: begun?.size)
	}

	private func came(_ have: Int64, of size: Int64, in read: Int) {
		guard read == reads, task != nil, !isAgain else { return }
		state = .reading(have: have, size: size)
	}

	/// Reads the file at `path` into the cache, off the main actor: with the facts of the copy kept, whose bytes do not
	/// come again while they hold; a copy the computer says holds that is not whole here is read again whole, and so is a
	/// file that changed while it was read, once. Of one whose line broke, `begun`, only the rest comes while it is still
	/// the same file. `came` hears how large it is, then how much came.
	@concurrent private nonisolated static func fetch(
		_ path: String, begun: FileBegun?, cache: FileCache, from connection: Connection, came: @escaping @MainActor @Sendable (Int64, Int64) -> Void
	) async -> Fetched {
		var (begun, keeps, again) = (begun, true, false)
		reads: while !Task.isCancelled {
			let have = keeps ? cache.facts(of: path) : nil
			let frames = await connection.pieces(.read(path, have: have, part: begun?.start))
			let fetch = begun?.fetch ?? FileFetch()
			var writing: FileHandle?
			defer { try? writing?.close() }
			var told = ContinuousClock.now
			do {
				for try await frame in frames {
					switch fetch.take(frame: frame) {
					case .nothing: continue
					case .folder(let path): return .folder(path)
					case .failed(let why): return .failed(why)
					case .changed where !again:
						(begun, again) = (nil, true)
						continue reads
					case .changed: return .failed("The file changes while it is read. It is read again once it is still.")
					case .same(let file):
						guard cache.facts(of: path) == FileFacts(size: Int64(file.size), mtime: file.mtime) else {
							(begun, keeps) = (nil, false)
							continue reads
						}
						let url = cache.url(of: path)
						return .whole(file, url, try FileCache.head(of: url, bytes: FileRead.previewBytes))
					case .bytes(let bytes, let have, let size, let whole):
						// The head makes the part; of another file now, it says another size.
						let part = try begun.flatMap { $0.size == Int64(size) ? $0 : nil } ?? FileBegun(fetch, of: Int64(size), in: cache)
						begun = part
						if writing == nil {
							// The head: as many of the bytes that came before count as it says, and the rest goes after them.
							writing = try FileHandle(forWritingTo: part.url)
							try writing?.truncate(atOffset: have)
						}
						if !bytes.isEmpty { try writing?.write(contentsOf: bytes) }
						if let whole {
							try writing?.close()
							// Its first bytes from what was written: the copy may be another read's by then.
							let head = try FileCache.head(of: part.url, bytes: FileRead.previewBytes)
							let url = try cache.publish(part.url, facts: FileFacts(size: Int64(whole.size), mtime: whole.mtime), of: path)
							return .whole(whole, url, head)
						}
						// How large it is as soon as its head tells, how much came at most ten times a second after.
						if bytes.isEmpty || ContinuousClock.now - told > .milliseconds(100) {
							told = .now
							Task { @MainActor in came(Int64(have), Int64(size)) }
						}
					}
				}
				return .ended
			} catch {
				return Task.isCancelled ? .ended : error is LinkError ? .broken(begun) : .failed(error.localizedDescription)
			}
		}
		return .ended
	}

	#if DEBUG
		private func apply(_ demo: (path: String, data: Data?, isFolder: Bool), in cache: FileCache) {
			path = demo.path
			if demo.isFolder { return state = .folder(demo.path) }
			guard let data = demo.data else { return state = .failed("Nothing is at this path") }
			let url = cache.url(of: demo.path)
			try? FileManager.default.createDirectory(at: cache.folder, withIntermediateDirectories: true)
			try? data.write(to: url)
			task = nil
			show(FetchedFile(path: demo.path, size: UInt64(data.count), mtime: 0), at: url, head: data.prefix(Self.previewBytes))
		}
	#endif

	private func show(_ file: FetchedFile, at url: URL, head: Data) {
		path = file.path
		self.url = url
		size = Int64(file.size)
		self.head = head
		isGone = false
		version += 1
		state = .whole
		if told.end(stamp: FileStamp(size: file.size, mtime: file.mtime)) { load() }
	}

	/// A copy of the whole file for another program, of its own: what that program changes stays in it.
	public func export() async throws -> URL {
		guard let url else { throw CocoaError(.fileNoSuchFile) }
		return try await FileCache.export(url, as: fileNameOf(path: path))
	}

	/// Nothing more of it comes.
	public func giveUp() {
		task?.cancel()
		(task, begun, isWaiting) = (nil, nil, false)
		_ = told.end(stamp: told.shown())
		state = url == nil ? .givenUp : .whole
	}

	/// Read it again, as asked.
	public func reload() { load() }

	/// It shows no more: nothing more is read or watched for it, and it holds none of its bytes.
	public func close() {
		task?.cancel()
		(task, begun, watching, head) = (nil, nil, nil, nil)
	}
}

/// The entries of a folder of a computer, as the file manager shows them: watched from the start, and read again when
/// the computer tells of a change, also one told while it was read or while the computer was away.
@MainActor @Observable public final class FolderList {
	public enum State: Equatable, Sendable {
		case reading(count: Int)
		case whole
		case failed(String)
	}

	public private(set) var state = State.reading(count: 0)
	/// Where it is, once the computer said so.
	public private(set) var path: String
	public private(set) var entries: [FileEntry] = []

	@ObservationIgnored private weak var remote: Remote?
	@ObservationIgnored private var task: Task<Void, Never>?
	@ObservationIgnored private var watching: FileWatch?
	/// What the computer told of it, against what shows: the core says when to read it again.
	@ObservationIgnored private let told = FileTold()
	@ObservationIgnored private let asked: String

	init(_ path: String, on remote: Remote) {
		(self.path, asked, self.remote) = (path, path, remote)
		watching = remote.watch(path) { [weak self] change, isAnswer in self?.heard(change, isAnswer: isAnswer) }
	}

	private func heard(_ change: FileChange, isAnswer: Bool) {
		if change.kind == nil, task == nil { state = .failed("This folder is gone from the computer.") }
		// A folder's watch tells only a real change, also one of an entry that leaves the folder's own facts: each is
		// listed again.
		if told.hear(stamp: change.stamp, isAnswer: isAnswer) || (!isAnswer && change.kind != nil && task == nil) { load() }
	}

	/// What a list comes to.
	private enum Listed: Sendable {
		case whole(String, [FileEntry])
		case failed(String)
		case ended
	}

	func load() {
		guard let remote else { return }
		task?.cancel()
		told.begin()
		let (asked, connection) = (asked, remote.connection)
		task = Task { [weak self] in
			#if DEBUG
				if let demo = remote.demoFolder?(asked), let self {
					(entries, state, task) = (demo, .whole, nil)
					_ = told.endList()
					return
				}
			#endif
			let listed = await Self.list(asked, from: connection) { [weak self] count in
				if let self, entries.isEmpty, case .reading = state { state = .reading(count: count) }
			}
			guard !Task.isCancelled, let self else { return }
			task = nil
			let again = told.endList()
			switch listed {
			case .whole(let path, let found):
				(self.path, entries, state) = (path, found, .whole)
			case .failed(let why): if entries.isEmpty { state = .failed(why) }
			case .ended: if entries.isEmpty { state = .failed("The computer stopped sending it.") }
			}
			if again { load() }
		}
	}

	/// The entries of a folder, off the main actor; `came` hears how many came so far.
	@concurrent private nonisolated static func list(_ path: String, from connection: Connection, came: @escaping @MainActor @Sendable (Int) -> Void) async -> Listed {
		var (found, at) = ([FileEntry](), path)
		do {
			for try await frame in await connection.pieces(.list(path)) {
				let piece = try JSONDecoder().decode(ListPiece.self, from: frame)
				if let error = piece.error { return .failed(error) }
				if let path = piece.path { at = path }
				found += (piece.entries ?? []).map(\.entry)
				if piece.more != true { return .whole(at, found) }
				let count = found.count
				Task { @MainActor in came(count) }
			}
			return .ended
		} catch {
			return Task.isCancelled || error is LinkError ? .ended : .failed(error.localizedDescription)
		}
	}

	public func reload() { load() }

	/// It shows no more: nothing more is read or watched for it.
	public func close() {
		task?.cancel()
		task = nil
		watching = nil
	}
}

/// Watches a file or folder while it lives: dropped, it watches no more.
public final class FileWatch {
	private let stop: @MainActor @Sendable () -> Void

	init(stop: @escaping @MainActor @Sendable () -> Void) { self.stop = stop }

	deinit {
		let stop = stop
		Task { @MainActor in stop() }
	}
}

/// One that watches a file or folder: by the path asked, and the one the computer answered, which its changes name.
struct FileWatcher {
	let asked: String
	var answered: String?
	let heard: @MainActor (FileChange, _ isAnswer: Bool) -> Void
}

extension Remote {
	/// A file of this computer, read now, in pieces at the pace of the line, and again whenever it changes while it shows.
	public func file(_ path: String) -> FileRead {
		let read = FileRead(path, on: self)
		read.load()
		return read
	}

	/// A folder of this computer, read now and again whenever it changes while it shows.
	public func folder(_ path: String) -> FolderList {
		let list = FolderList(path, on: self)
		list.load()
		return list
	}

	/// What is at these paths, as the computer resolves them; nothing where nothing is.
	public func stat(_ paths: [String]) async throws -> [FileFound?] {
		struct Found: Decodable { var files: [FileFound?] }
		return try await ask(.stat(paths), for: Found.self).files
	}

	/// Where a path a conversation names is: `~` in the home folder, a relative one in `folder`.
	public func whole(_ path: String, in folder: String?) -> String? { fileWholePath(path: path, folder: folder, home: home) }

	/// `heard` hears of the file or folder at `path` while what this answers lives: what the computer answers each time
	/// it is watched, on every connection, and each change it tells. Each watch is the computer's own, as is its end.
	func watch(_ path: String, heard: @escaping @MainActor (FileChange, _ isAnswer: Bool) -> Void) -> FileWatch {
		let token = UUID()
		watchers[token] = FileWatcher(asked: path, heard: heard)
		if state == .online { askWatch(token) }
		return FileWatch { [weak self] in
			guard let self, watchers.removeValue(forKey: token) != nil, state == .online else { return }
			Task { _ = try? await ask(.unwatch(path)) }
		}
	}

	/// Asks the computer to watch it, and tells what it answered: what is there now, or that nothing is.
	private func askWatch(_ token: UUID) {
		guard let asked = watchers[token]?.asked else { return }
		Task {
			let change: FileChange
			do {
				let found = try await ask(.watch(asked), for: FileFound.self)
				change = FileChange(path: found.path, kind: found.kind, size: found.size, mtime: found.mtime)
			} catch LinkError.refused {
				change = FileChange(path: asked)
			} catch {
				// The link went: the next one asks again.
				return
			}
			guard watchers[token] != nil else { return }
			watchers[token]?.answered = change.path
			watchers[token]?.heard(change, true)
		}
	}

	/// A change the computer told of, to who watches it.
	func tell(_ change: FileChange) {
		for watcher in watchers.values where watcher.answered == change.path || watcher.asked == change.path { watcher.heard(change, false) }
	}

	/// What the app watches, asked for again on a new connection: the computer knew only the one before, and what it
	/// answers now tells what changed while it was away.
	func watchAgain() {
		reaches += 1
		for token in watchers.keys { askWatch(token) }
	}
}

/// A file a conversation names, as the app writes it into a text as a link: `omoi-file:open?path=src/a.rs&first=12`.
/// `open`: a link or a step names it, and it opens at once; `find`: code written as a file's name, which opens once the
/// computer says it is there. The path is as written: the conversation's folder says where it is.
public struct FileLink: Hashable, Sendable {
	public var path: String
	public var first: Int?
	public var last: Int?
	/// It may name no file: the computer is asked first.
	public var isFound: Bool

	public static let scheme = "omoi-file"

	public init(path: String, first: Int? = nil, last: Int? = nil, isFound: Bool = false) {
		(self.path, self.first, self.last, self.isFound) = (path, first, last, isFound)
	}

	public init(_ target: FileTarget, isFound: Bool) {
		self.init(path: target.path, first: target.firstLine.map(Int.init), last: target.lastLine.map(Int.init), isFound: isFound)
	}

	public init?(_ url: URL) {
		guard url.scheme == Self.scheme, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
		let items = parts.queryItems ?? []
		func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
		guard let path = value("path"), !path.isEmpty else { return nil }
		self.init(path: path, first: value("first").flatMap(Int.init), last: value("last").flatMap(Int.init), isFound: parts.path == "find")
	}

	public var url: URL? {
		var parts = URLComponents()
		parts.scheme = Self.scheme
		parts.path = isFound ? "find" : "open"
		parts.queryItems = [URLQueryItem(name: "path", value: path)] + [("first", first), ("last", last)].compactMap { name, line in line.map { URLQueryItem(name: name, value: String($0)) } }
		return parts.url
	}

	/// The lines it points at, where it names some.
	public var lines: ClosedRange<Int>? { first.map { $0...max($0, last ?? $0) } }
}
