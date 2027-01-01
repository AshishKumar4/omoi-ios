import Foundation
import Observation
import OmoiCore

/// The size and time of a file, as the computer tells them: what the app keeps with its bytes, to ask again only once
/// they changed.
public struct FileFacts: Codable, Hashable, Sendable {
	public var size: Int64
	/// Epoch milliseconds, with their fractions.
	public var mtime: Double

	public init(size: Int64, mtime: Double) { (self.size, self.mtime) = (size, mtime) }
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

/// A file or folder the app watches changed, with its facts now; without a kind, it is gone.
public struct FileChange: Decodable, Sendable {
	public var path: String
	public var kind: String?
	public var size: Int64?
	public var mtime: Double?
}

/// One frame of a list or a read, as the computer sends it (`docs/remote-protocol.md`, Files).
struct FilePiece: Decodable {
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
	var kind: String?
	var size: Int64?
	var mtime: Double?
	var same: Bool?
	var at: Int64?
	var data: String?
	var end: Bool?
	var error: String?
	var entries: [Entry]?
	var more: Bool?
}

/// Where the app keeps the files it read of one computer: their bytes, under a name of their own that ends as the file
/// does, so the system knows their kind; and beside them the facts to ask again with.
public struct FileCache: Sendable {
	let folder: URL

	public init(computer: String) {
		let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
		folder = caches.appending(path: "Omoi files", directoryHint: .isDirectory).appending(path: computer, directoryHint: .isDirectory)
	}

	/// The copy of a file, by its path: the same path is always the same copy.
	public func url(of path: String) -> URL {
		// FNV-1a: the same name on every start, unlike Swift's own hash.
		var hash: UInt64 = 0xcbf2_9ce4_8422_2325
		for byte in path.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
		let name = fileNameOf(path: path)
		return folder.appending(path: String(hash, radix: 16) + "-" + (name.isEmpty ? "file" : name))
	}

	func facts(of path: String) -> FileFacts? {
		guard let data = try? Data(contentsOf: url(of: path).appendingPathExtension("json")) else { return nil }
		guard FileManager.default.fileExists(atPath: url(of: path).path) else { return nil }
		return try? JSONDecoder().decode(FileFacts.self, from: data)
	}

	/// Keeps the bytes, then their facts: a copy without facts is never taken for a whole one.
	func keep(_ data: Data, facts: FileFacts, of path: String) -> URL? {
		let file = url(of: path)
		let meta = file.appendingPathExtension("json")
		try? FileManager.default.removeItem(at: meta)
		do {
			try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
			try data.write(to: file, options: .atomic)
			try JSONEncoder().encode(facts).write(to: meta, options: .atomic)
			return file
		} catch { return nil }
	}
}

/// A file of a computer as a view shows it: on its way, with how much came; whole, with its bytes and the copy the app
/// keeps; a folder; or why not. While it is shown it is watched, and read again when it changes.
@MainActor @Observable public final class FileRead {
	public enum State: Equatable, Sendable {
		case reading(have: Int64, size: Int64?)
		case whole
		/// A folder: it opens as one.
		case folder(String)
		case failed(String)
		case givenUp
	}

	public private(set) var state = State.reading(have: 0, size: nil)
	/// Where it is, as asked, and once the computer said so, links followed.
	public private(set) var path: String
	public private(set) var data: Data?
	/// The copy the app keeps, for the system to show, share and open with another program.
	public private(set) var url: URL?
	/// Grows with each new state of its bytes: a view keeps the reader's place when only this changes.
	public private(set) var version = 0
	/// It was on the computer, and is gone: what shows is what it was.
	public private(set) var isGone = false
	/// Once the bytes came and were read again for a change: the read now is of a change, and shows no progress bar.
	public var isAgain: Bool { version > 0 }

	@ObservationIgnored private weak var remote: Remote?
	@ObservationIgnored private var reading: String?
	@ObservationIgnored private var task: Task<Void, Never>?
	@ObservationIgnored private var watching: FileWatch?
	@ObservationIgnored private let asked: String

	init(_ path: String, on remote: Remote) {
		(self.path, asked, self.remote) = (path, path, remote)
	}

	/// Reads it, with what the app keeps: while its size and time hold, nothing comes again.
	func load() {
		guard let remote else { return }
		stop()
		if !isAgain { state = .reading(have: 0, size: nil) }
		task = Task { [weak self] in
			guard let self else { return }
			#if DEBUG
				if let demo = remote.demoFile?(asked) {
					apply(demo)
					return
				}
			#endif
			let cache = remote.fileCache
			let have = cache.facts(of: asked)
			let (id, frames) = await remote.connection.pieces(.read(asked, have: have))
			reading = id
			var bytes = Data()
			var facts: FileFacts?
			do {
				for try await frame in frames {
					// A read asked for again, or given up, tells nothing more: the one after it does.
					if Task.isCancelled { return }
					let piece = try JSONDecoder().decode(FilePiece.self, from: frame)
					if let error = piece.error { throw LinkError.refused(error) }
					if let path = piece.path {
						self.path = path
						if piece.kind == "folder" {
							state = .folder(path)
							return
						}
						facts = FileFacts(size: piece.size ?? 0, mtime: piece.mtime ?? 0)
						if piece.same == true, let kept = try? Data(contentsOf: cache.url(of: asked)) {
							show(kept, at: cache.url(of: asked))
							return
						}
						bytes.reserveCapacity(Int(piece.size ?? 0))
					}
					if let data = piece.data, let decoded = Data(base64Encoded: data) {
						guard piece.at == Int64(bytes.count) else { throw LinkError.refused("A piece of the file was lost on the way.") }
						bytes.append(decoded)
					}
					if piece.end == true, let facts {
						show(bytes, at: cache.keep(bytes, facts: facts, of: asked))
						return
					}
					if !isAgain { state = .reading(have: Int64(bytes.count), size: facts?.size) }
				}
				if Task.isCancelled { return }
				// The stream ended without its last piece: given up.
				if state != .whole { state = isAgain ? .whole : .givenUp }
			} catch {
				if Task.isCancelled { return }
				if isAgain, data != nil { state = .whole } else { state = .failed(error.localizedDescription) }
			}
			reading = nil
		}
	}

	#if DEBUG
		private func apply(_ demo: (path: String, data: Data?, isFolder: Bool)) {
			path = demo.path
			if demo.isFolder { state = .folder(demo.path) } else if let data = demo.data { show(data, at: nil) } else { state = .failed("Nothing is at this path") }
		}
	#endif

	private func show(_ bytes: Data, at url: URL?) {
		data = bytes
		self.url = url
		version += 1
		state = .whole
		reading = nil
		watch()
	}

	/// Watched while it shows, by where the computer has it: a change reads it again.
	private func watch() {
		guard watching == nil, let remote else { return }
		watching = remote.watch(path) { [weak self] change in
			guard let self else { return }
			if change.kind == nil {
				isGone = true
			} else if reading == nil {
				isGone = false
				load()
			}
		}
	}

	/// Nothing more of it comes.
	public func giveUp() {
		stop()
		if data == nil { state = .givenUp }
	}

	/// What is being read of it, on the computer as here, ends.
	private func stop() {
		task?.cancel()
		if let reading, let remote { Task { await remote.connection.stop(reading: reading) } }
		reading = nil
	}

	/// Read it again, as asked.
	public func reload() { load() }

	/// It shows no more: nothing more is read or watched for it.
	public func close() {
		giveUp()
		watching = nil
	}
}

/// The entries of a folder of a computer, as the file manager shows them: read again when the folder changes.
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
	@ObservationIgnored private var reading: String?
	@ObservationIgnored private var watching: FileWatch?

	init(_ path: String, on remote: Remote) { (self.path, self.remote) = (path, remote) }

	func load() {
		guard let remote else { return }
		stop()
		task = Task { [weak self] in
			guard let self else { return }
			#if DEBUG
				if let demo = remote.demoFolder?(path) {
					entries = demo
					state = .whole
					return
				}
			#endif
			let (id, frames) = await remote.connection.pieces(.list(path))
			reading = id
			var found: [FileEntry] = []
			do {
				for try await frame in frames {
					// A read asked for again, or given up, tells nothing more: the one after it does.
					if Task.isCancelled { return }
					let piece = try JSONDecoder().decode(FilePiece.self, from: frame)
					if let error = piece.error { throw LinkError.refused(error) }
					if let path = piece.path { self.path = path }
					found += (piece.entries ?? []).map(\.entry)
					if piece.more == true { if entries.isEmpty { state = .reading(count: found.count) } } else {
						entries = found
						state = .whole
						watch()
					}
				}
			} catch {
				if Task.isCancelled { return }
				if entries.isEmpty { state = .failed(error.localizedDescription) }
			}
			if Task.isCancelled { return }
			reading = nil
		}
	}

	private func watch() {
		guard watching == nil, let remote else { return }
		watching = remote.watch(path) { [weak self] change in
			guard let self else { return }
			if change.kind == nil { state = .failed("This folder is gone from the computer.") } else if reading == nil { load() }
		}
	}

	public func reload() { load() }

	public func close() {
		stop()
		watching = nil
	}

	/// What is being read of it, on the computer as here, ends.
	private func stop() {
		task?.cancel()
		if let reading, let remote { Task { await remote.connection.stop(reading: reading) } }
		reading = nil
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

	/// `changed` hears of the file or folder at `path`, as the computer resolved it, while what this answers lives.
	func watch(_ path: String, changed: @escaping @MainActor (FileChange) -> Void) -> FileWatch {
		let token = UUID()
		let first = watchers[path, default: [:]].isEmpty
		watchers[path, default: [:]][token] = changed
		if first, state == .online { Task { _ = try? await ask(.watch(path)) } }
		return FileWatch { [weak self] in
			guard let self else { return }
			watchers[path]?[token] = nil
			if watchers[path]?.isEmpty == true {
				watchers[path] = nil
				if state == .online { Task { _ = try? await ask(.unwatch(path)) } }
			}
		}
	}

	/// A change the computer told of, to who watches it.
	func tell(_ change: FileChange) {
		let listeners = watchers[change.path].map { Array($0.values) } ?? []
		for listener in listeners { listener(change) }
	}

	/// What the app watches, asked for again on a new connection: the computer knew only the one before.
	func watchAgain() {
		for path in watchers.keys { Task { _ = try? await ask(.watch(path)) } }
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
