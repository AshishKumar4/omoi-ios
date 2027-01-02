import Foundation
import OmpRpc
import Synchronization
import Testing

@testable import OmpKit

/// A computer whose files the test changes: it answers reads, watches and pins as the service does
/// (`docs/remote-protocol.md`, Files), a read in pieces of 30000 bytes, as the service cuts them at the pace of the line.
final class FilePC: Sendable {
	struct File {
		var bytes: Data
		var mtime: Double
	}

	struct Read {
		var id: String
		var path: String
		/// What it carried of the copy the app keeps: `size@mtime`.
		var have: String?
		/// What it carried of a read that broke off: where it goes on.
		var at: Int?
	}

	private struct State {
		var files: [String: File] = [:]
		var reads: [Read] = []
		var stopped: [String] = []
		var watched: [String] = []
		var unwatched: [String] = []
		/// Reads of these paths wait for the test to send them.
		var holds: Set<String> = []
		/// The next read of these paths ends as changed under it, after its head and first piece.
		var breaks: Set<String> = []
		/// Before it says the copy the app keeps holds.
		var beforeSame: (@Sendable () -> Void)?
		var pins: [Double] = []
		var pongs: [Int] = []
	}

	private let state = Mutex(State())
	let machine: String

	init(machine: String = "m1", files: [String: Data] = [:], pins: [Double] = []) {
		self.machine = machine
		state.withLock { state in
			state.files = files.mapValues { File(bytes: $0, mtime: 1_000.5) }
			state.pins = pins
		}
	}

	var ready: String { #"{"t":"ready","name":"pc","v":1,"features":["files","pins"],"home":"/home/a","machine":"\#(machine)"}"# }
	var reads: [Read] { state.withLock { $0.reads } }
	var stopped: [String] { state.withLock { $0.stopped } }
	var watched: [String] { state.withLock { $0.watched } }
	var unwatched: [String] { state.withLock { $0.unwatched } }
	var pins: [Double] { state.withLock { $0.pins } }
	var pongs: [Int] { state.withLock { $0.pongs } }
	func bytes(_ path: String) -> Data? { state.withLock { $0.files[path]?.bytes } }
	func hold(_ path: String) { state.withLock { _ = $0.holds.insert(path) } }
	func release(_ path: String) { state.withLock { _ = $0.holds.remove(path) } }
	func breakNext(_ path: String) { state.withLock { _ = $0.breaks.insert(path) } }
	func beforeSame(_ act: @escaping @Sendable () -> Void) { state.withLock { $0.beforeSame = act } }

	/// It changes on the computer: its time moves on.
	func change(_ path: String, to bytes: Data) {
		state.withLock { state in
			let mtime = (state.files[path]?.mtime ?? 1_000.5) + 1
			state.files[path] = File(bytes: bytes, mtime: mtime)
		}
	}

	func remove(_ path: String) { state.withLock { _ = $0.files.removeValue(forKey: path) } }

	/// What the computer tells the app that watches it.
	func changed(_ path: String) -> String {
		state.withLock { state in
			guard let file = state.files[path] else { return #"{"t":"changed","path":"\#(path)"}"# }
			return #"{"t":"changed","path":"\#(path)","kind":"file","size":\#(file.bytes.count),"mtime":\#(file.mtime)}"#
		}
	}

	/// A whole read of `path` under `id`: its head, then its bytes in pieces.
	func frames(of path: String, id: String) -> [String] {
		state.withLock { state in
			guard let file = state.files[path] else { return [#"{"t":"read","id":"\#(id)","error":"Nothing is at this path"}"#] }
			return Self.frames(of: file, at: path, id: id)
		}
	}

	private static func frames(of file: File, at path: String, id: String, from: Int = 0) -> [String] {
		let head = #"{"t":"read","id":"\#(id)","path":"\#(path)","kind":"file","size":\#(file.bytes.count),"mtime":\#(file.mtime),"mark":"\#(file.mtime)"\#(from > 0 ? #","at":\#(from)"# : "")\#(file.bytes.isEmpty ? #","end":true"# : "")}"#
		let pieces = stride(from: from, to: file.bytes.count, by: 30_000).map { at in
			let piece = file.bytes[at..<min(at + 30_000, file.bytes.count)]
			let end = at + piece.count >= file.bytes.count ? #","end":true"# : ""
			return #"{"t":"read","id":"\#(id)","at":\#(at),"data":"\#(piece.base64EncodedString())"\#(end)}"#
		}
		return [head] + pieces
	}

	func answer(_ sent: Data) -> [String] {
		guard let request = try? JSONSerialization.jsonObject(with: sent) as? [String: Any], let op = request["op"] as? String else { return [] }
		let id = request["id"] as? String ?? ""
		let done = #"{"t":"result","id":"\#(id)","data":{}}"#
		switch op {
		case "pong":
			state.withLock { $0.pongs.append(request["n"] as? Int ?? -1) }
			return []
		case "watch":
			let path = request["path"] as? String ?? ""
			return state.withLock { state in
				state.watched.append(path)
				guard let file = state.files[path] else { return [#"{"t":"result","id":"\#(id)","error":"Nothing is at this path"}"#] }
				return [#"{"t":"result","id":"\#(id)","data":{"path":"\#(path)","kind":"file","size":\#(file.bytes.count),"mtime":\#(file.mtime)}}"#]
			}
		case "unwatch":
			state.withLock { $0.unwatched.append(request["path"] as? String ?? "") }
			return [done]
		case "stop":
			state.withLock { $0.stopped.append(request["read"] as? String ?? "") }
			return [done]
		case "unpin":
			let at = request["at"] as? Double
			state.withLock { $0.pins.removeAll { $0 == at } }
			return [done]
		case "read":
			let path = request["path"] as? String ?? ""
			let (have, part) = (request["have"] as? [String: Any], request["part"] as? [String: Any])
			let (frames, beforeSame): ([String], (@Sendable () -> Void)?) = state.withLock { state in
				state.reads.append(Read(id: id, path: path, have: have.map { "\($0["size"] ?? "")@\($0["mtime"] ?? "")" }, at: part?["at"] as? Int))
				if state.holds.contains(path) { return ([], nil) }
				guard let file = state.files[path] else { return ([#"{"t":"read","id":"\#(id)","error":"Nothing is at this path"}"#], nil) }
				let head = #""t":"read","id":"\#(id)","path":"\#(path)","kind":"file","size":\#(file.bytes.count),"mtime":\#(file.mtime)"#
				if (have?["size"] as? Int) == file.bytes.count, (have?["mtime"] as? Double) == file.mtime { return (["{\(head),\"same\":true,\"end\":true}"], state.beforeSame) }
				let frames = Self.frames(of: file, at: path, id: id, from: part?["mark"] as? String == "\(file.mtime)" ? part?["at"] as? Int ?? 0 : 0)
				if state.breaks.remove(path) != nil {
					return (Array(frames.prefix(2)) + [#"{"t":"read","id":"\#(id)","error":"It changed while it was read.","changed":true}"#], nil)
				}
				return (frames, nil)
			}
			beforeSame?()
			return frames
		default: return []
		}
	}
}

/// Reaches the computer through each link in turn, as a connection that was cut reaches it again.
private final class Reach: Sendable {
	private let links: Mutex<[HandLink]>
	init(_ links: [HandLink]) { self.links = Mutex(links) }
	/// It is reached no more.
	func leave() { links.withLock { $0 = [] } }
	func next() throws -> any Link {
		try links.withLock { links in
			guard !links.isEmpty else { throw LinkError.disconnected }
			return links.count > 1 ? links.removeFirst() : links[0]
		}
	}
}

/// The files of a computer as the apps read them, through the real connection: in pieces to disk, never whole in
/// memory; kept, and asked for again with the size and time of what is kept, so that nothing comes twice, and never
/// taken from a copy changed here or of another machine; read again by themselves whenever the computer tells of a
/// change, also one told while they were read or while it was away; and given up at once, leaving nothing behind.
@MainActor struct FilesTests {
	private func wait(_ what: String, seconds: Double = 20, for condition: () -> Bool) async throws {
		let end = Date.now.addingTimeInterval(seconds)
		while !condition() {
			guard Date.now < end else { throw LinkError.refused("Timed out waiting for \(what)") }
			try await Task.sleep(for: .milliseconds(10))
		}
	}

	private static let path = "/home/a/report.pdf"
	private static let bytes = Data((0..<70_000).map { UInt8($0 % 251) })

	/// A computer reached through `links`, in turn, online.
	private func reached(_ links: [HandLink]) async throws -> Remote {
		let reach = Reach(links)
		let remote = Remote(name: "pc", copy: "files-test-\(UUID().uuidString)", connection: Connection(watching: []) { try reach.next() })
		await remote.start()
		try await wait("the computer") { remote.state == .online && remote.features.contains("files") }
		return remote
	}

	private func link(_ pc: FilePC) -> HandLink { HandLink(first: [pc.ready, #"{"t":"sessions","sessions":[]}"#]) { pc.answer($0) } }

	/// The parts of reads the app writes to disk as they come, of this computer.
	private func parts(of remote: Remote) -> [String] {
		((try? FileManager.default.contentsOfDirectory(atPath: remote.fileCache.folder.path)) ?? []).filter { $0.hasPrefix(".part-") }
	}

	/// How much of the one read there is came to disk.
	private func written(to remote: Remote) -> Int? {
		parts(of: remote).first.flatMap { try? FileManager.default.attributesOfItem(atPath: remote.fileCache.folder.appending(path: $0).path)[.size] as? Int }
	}

	/// The `end` of a file's last piece is yes or no, that of a terminal's screen is a word: reading one as the other ended
	/// the link with every terminal that ended.
	@Test func aTerminalThatEndsLeavesTheLinkAsItIs() async throws {
		let link = HandLink(first: [#"{"t":"ready","name":"pc","v":1,"features":["files"],"home":"/home/a"}"#, #"{"t":"sessions","sessions":[]}"#])
		let remote = Remote(name: "pc", copy: "files-test-\(UUID().uuidString)", connection: Connection(watching: []) { link })
		await remote.start()
		try await wait("the computer") { remote.state == .online }
		link.give([
			#"{"v":"VIEW","n":2,"end":"exited"}"#,
			#"{"t":"sessions","sessions":[{"pid":100,"sessionId":"A","name":"a","project":"/home/a/shop","status":"idle","since":1,"runningAgents":0,"controllable":true}]}"#,
		])
		try await wait("what came after it") { remote.sessions.map(\.pid) == [100] }
		#expect(remote.state == .online)
		#expect(link.opens == 1)
	}

	/// Whole on disk, as the computer has it, its first bytes alone in memory; asked for again with what is kept, when
	/// none of its bytes come again; read again by itself when it changes. The computer's pings are answered.
	@Test func aFileComesToDiskIsKeptAndReadAgainOnlyOnceItChanged() async throws {
		let large = Data((0..<(3 << 20)).map { UInt8($0 % 253) })
		let pc = FilePC(files: [Self.path: Self.bytes, "/home/a/large.log": large])
		let link = link(pc)
		let remote = try await reached([link])
		try await wait("the first pong") { pc.pongs == [0] }
		link.give([#"{"t":"ping","n":7}"#])
		try await wait("the pong of the ping") { pc.pongs == [0, 7] }

		let first = remote.file(Self.path)
		try await wait("the whole file") { first.state == .whole }
		#expect(first.url.map { (try? Data(contentsOf: $0)) == Self.bytes } == true)
		#expect(first.head == Self.bytes && !first.isCut && first.size == 70_000)
		// Watched from the start, by the path asked.
		#expect(pc.watched == [Self.path])

		// Opened again, it is asked for with what the app keeps, and none of its bytes come again.
		let again = remote.file(Self.path)
		try await wait("the file again") { again.state == .whole }
		#expect(again.head == Self.bytes)
		#expect(pc.reads.map(\.have) == [nil, "70000@1000.5"])

		// Changed on the computer: a file that shows is read again by itself, with what the app keeps.
		pc.change(Self.path, to: Data("changed".utf8))
		link.give([pc.changed(Self.path)])
		try await wait("the new state") { first.head == Data("changed".utf8) && again.head == Data("changed".utf8) }
		#expect(first.version == 2)
		#expect(pc.reads.count == 4 && pc.reads[2].have == "70000@1000.5")

		// Larger than what shows: whole on disk, its first bytes alone in memory, and no part of it left.
		let log = remote.file("/home/a/large.log")
		try await wait("the large file") { log.state == .whole }
		#expect(log.head?.count == FileRead.previewBytes && log.isCut && log.size == Int64(large.count))
		#expect(log.url.map { (try? Data(contentsOf: $0)) == large } == true)
		#expect(parts(of: remote).isEmpty)
		for read in [first, again, log] { read.close() }
		await remote.forget()
		#expect(!FileManager.default.fileExists(atPath: remote.fileCache.folder.path))
	}

	/// A file of 3 GB is read by its size alone: its bytes go to disk as they come, memory does not grow by them, and
	/// one that ends short of its size is never shown as whole. Given up, it leaves nothing behind.
	@Test func aFileOf3GBIsReadByItsSizeAlone() async throws {
		let path = "/home/a/film.mov"
		let pc = FilePC()
		pc.hold(path)
		let link = link(pc)
		let remote = try await reached([link])
		let before = Self.resident()
		let film = remote.file(path)
		try await wait("the read") { pc.reads.contains { $0.path == path } }
		let id = try #require(pc.reads.last?.id)
		let piece = Data(repeating: 7, count: 30_000).base64EncodedString()
		link.give([#"{"t":"read","id":"\#(id)","path":"\#(path)","kind":"file","size":3000000000,"mtime":5}"#] + (0..<40).map { #"{"t":"read","id":"\#(id)","at":\#($0 * 30_000),"data":"\#(piece)"}"# })
		try await wait("the pieces on disk") { written(to: remote) == 1_200_000 }
		try await wait("how much came") { if case .reading(_, 3_000_000_000?) = film.state { true } else { false } }
		#expect(film.url == nil && film.head == nil)
		if let before, let now = Self.resident() { #expect(now - before < 200 << 20, "memory grew by \(now - before) bytes") }
		// It ends short of the size its head told: never whole.
		link.give([#"{"t":"read","id":"\#(id)","at":1200000,"data":"\#(piece)","end":true}"#])
		try await wait("the end") { if case .failed = film.state { true } else { false } }
		#expect(film.url == nil && parts(of: remote).isEmpty)
		film.close()
		try await wait("the watch ended") { pc.unwatched == [path] }
		#expect(remote.watchers.isEmpty)
		await remote.forget()
	}

	/// Closed, or read again, while its request is on its way: the read it asked for is stopped on the computer, a late
	/// answer to it shows nothing, and no part of it stays.
	@Test func aReadClosedOrReadAgainWhileAskedStops() async throws {
		let pc = FilePC(files: [Self.path: Self.bytes])
		pc.hold(Self.path)
		let link = link(pc)
		let remote = try await reached([link])
		// Closed before it was asked: it is not, or it is stopped.
		let gone = remote.file(Self.path)
		gone.close()
		try await Task.sleep(for: .milliseconds(200))
		#expect(pc.reads.allSatisfy { pc.stopped.contains($0.id) })
		try await wait("the watch ended") { pc.unwatched == [Self.path] }

		// Closed while its request is on its way: stopped on the computer, and what comes of it shows nothing.
		let read = remote.file(Self.path)
		try await wait("the read asked") { pc.reads.count == pc.stopped.count + 1 }
		let asked = try #require(pc.reads.last?.id)
		read.close()
		try await wait("the read stopped") { pc.stopped.contains(asked) }
		link.give(pc.frames(of: Self.path, id: asked))
		try await Task.sleep(for: .milliseconds(200))
		#expect(read.url == nil && parts(of: remote).isEmpty)
		try await wait("both watches ended") { pc.unwatched == [Self.path, Self.path] }

		// Read again twice, each while the read before was on its way: those are stopped, and only the last one shows,
		// whatever comes of the others.
		let before = pc.reads.count
		let shown = remote.file(Self.path)
		try await wait("the first read asked") { pc.reads.count == before + 1 }
		shown.reload()
		try await wait("the second read asked") { pc.reads.count == before + 2 }
		shown.reload()
		try await wait("the third read asked") { pc.reads.count == before + 3 }
		let ids = pc.reads.suffix(3).map(\.id)
		try await wait("the two before stopped") { pc.stopped.contains(ids[0]) && pc.stopped.contains(ids[1]) }
		#expect(!pc.stopped.contains(ids[2]))
		pc.change(Self.path, to: Data("the last".utf8))
		link.give(pc.frames(of: Self.path, id: ids[2]))
		try await wait("the last read") { shown.state == .whole }
		pc.change(Self.path, to: Data("an old read".utf8))
		link.give(pc.frames(of: Self.path, id: ids[0]))
		try await Task.sleep(for: .milliseconds(200))
		#expect(shown.head == Data("the last".utf8))
		shown.close()
		await remote.forget()
	}

	/// A change told while it is read is read once the read ends; one the computer ends the read with is read again at
	/// once, by itself.
	@Test func aChangeDuringAReadIsReadAgain() async throws {
		let pc = FilePC(files: [Self.path: Self.bytes])
		pc.hold(Self.path)
		let link = link(pc)
		let remote = try await reached([link])
		let read = remote.file(Self.path)
		try await wait("the read asked, and watched") { pc.reads.count == 1 && pc.watched.count == 1 }
		let frames = pc.frames(of: Self.path, id: pc.reads[0].id)
		link.give(Array(frames.prefix(2)))
		pc.change(Self.path, to: Data("while it was read".utf8))
		link.give([pc.changed(Self.path)] + frames.dropFirst(2))
		try await wait("read again") { pc.reads.count == 2 }
		link.give(pc.frames(of: Self.path, id: pc.reads[1].id))
		try await wait("the new state") { read.head == Data("while it was read".utf8) }

		// The computer ends a read the file changed under: it is read again by itself, once.
		let other = "/home/a/notes.md"
		pc.change(other, to: Data("first".utf8))
		let notes = remote.file(other)
		try await wait("notes") { notes.state == .whole }
		pc.change(other, to: Data(repeating: 65, count: 70_000))
		pc.breakNext(other)
		link.give([pc.changed(other)])
		try await wait("read again after it changed under the read") { notes.head == Data(repeating: 65, count: 70_000) }
		#expect(pc.reads.filter { $0.path == other }.count == 3)
		#expect(parts(of: remote).isEmpty)
		read.close()
		notes.close()
		await remote.forget()
	}

	/// What changed while the computer was away shows once it is back: the watch's answer tells it.
	@Test func aFileThatChangedWhileAwayIsReadAgain() async throws {
		let pc = FilePC(files: [Self.path: Self.bytes])
		let (first, again) = (link(pc), link(pc))
		let remote = try await reached([first, again])
		let read = remote.file(Self.path)
		try await wait("the file") { read.state == .whole }
		// It changes while the app hears nothing of it, and the link goes.
		pc.change(Self.path, to: Data("changed while away".utf8))
		first.close()
		try await wait("back, and the new state") { again.wasOpened && remote.state == .online && read.head == Data("changed while away".utf8) }
		// Asked with what was kept: the machine is the same.
		#expect(pc.reads.map(\.have) == [nil, "70000@1000.5"])
		#expect(pc.watched == [Self.path, Self.path])
		read.close()
		await remote.forget()
	}

	/// The line breaks while a file comes: what came stays, and once the computer is back only the rest of it comes. Changed
	/// meanwhile, or of another machine at the same address, it is read from the first byte on; gone meanwhile, it says so.
	/// Given up while the computer is away, it is not read by itself.
	@Test func aReadGoesOnWhereTheLineBroke() async throws {
		let other = Data((0..<70_000).map { UInt8($0 % 249) })
		/// Breaks the line after 60000 bytes of 70000, and lets the computer come back, or stay away.
		func broken(_ pc: FilePC, back: FilePC?, meanwhile: () -> Void = {}) async throws -> (remote: Remote, read: FileRead) {
			pc.hold(Self.path)
			let first = link(pc)
			let reach = Reach([first] + (back.map { [link($0)] } ?? []))
			let remote = Remote(name: "pc", copy: "files-test-\(UUID().uuidString)", connection: Connection(watching: []) { try reach.next() })
			await remote.start()
			try await wait("the computer") { remote.state == .online && remote.features.contains("files") }
			let read = remote.file(Self.path)
			try await wait("the read asked") { pc.reads.count == 1 }
			first.give(Array(pc.frames(of: Self.path, id: pc.reads[0].id).prefix(3)))
			try await wait("two pieces") { written(to: remote) == 60_000 }
			meanwhile()
			pc.release(Self.path)
			if back == nil { reach.leave() }
			first.close()
			return (remote, read)
		}

		for (name, back, bytes, at) in [
			("the same file", nil, Self.bytes, 60_000), ("another file", nil, other, 60_000), ("another machine", FilePC(machine: "m2", files: [Self.path: other]), other, nil),
		] as [(String, FilePC?, Data, Int?)] {
			let pc = FilePC(files: [Self.path: Self.bytes])
			let (remote, read) = try await broken(pc, back: back ?? pc) { if back == nil, bytes != Self.bytes { pc.change(Self.path, to: bytes) } }
			try await wait("\(name), whole") { read.state == .whole }
			#expect(!read.isWaiting && read.url.map { (try? Data(contentsOf: $0)) == bytes } == true, "\(name)")
			#expect((back ?? pc).reads.last?.at == at, "\(name)")
			#expect(parts(of: remote).isEmpty, "\(name)")
			read.close()
			await remote.forget()
		}

		let gone = FilePC(files: [Self.path: Self.bytes])
		let (remote, read) = try await broken(gone, back: gone) { gone.remove(Self.path) }
		try await wait("that it is gone") { if case .failed = read.state { true } else { false } }
		#expect(!read.isWaiting && parts(of: remote).isEmpty)
		read.close()
		await remote.forget()

		let (away, waiting) = try await broken(FilePC(files: [Self.path: Self.bytes]), back: nil)
		try await wait("that it waits") { waiting.isWaiting && waiting.state == .reading(have: 60_000, size: 70_000) }
		waiting.giveUp()
		#expect(waiting.state == .givenUp && !waiting.isWaiting && parts(of: away).isEmpty)
		waiting.close()
		await away.forget()
	}

	/// A copy changed or removed here is never taken for the computer's: it is read again whole. Nor is one of another
	/// machine reached by the same name, even of the same size and time.
	@Test func aCopyChangedHereOrOfAnotherMachineIsReadAgain() async throws {
		let pc = FilePC(files: [Self.path: Self.bytes])
		let other = FilePC(machine: "m2", files: [Self.path: Data(Self.bytes.reversed())])
		let (first, second) = (link(pc), link(other))
		let remote = try await reached([first, second])
		let read = remote.file(Self.path)
		try await wait("the file") { read.state == .whole }
		let kept = try #require(read.url)
		read.close()

		// Changed here, as an editor given the copy would have: read again whole.
		try Data("edited here".utf8).write(to: kept)
		let edited = remote.file(Self.path)
		try await wait("read again") { edited.state == .whole && pc.reads.count == 2 }
		#expect(pc.reads[1].have == nil && edited.head == Self.bytes)
		edited.close()

		// Removed between what was asked and the computer's answer that it holds: asked again without it.
		pc.beforeSame { try? FileManager.default.removeItem(at: kept) }
		let removed = remote.file(Self.path)
		try await wait("read again whole") { removed.state == .whole && pc.reads.count == 4 }
		#expect(pc.reads.suffix(2).map(\.have) == ["70000@1000.5", nil] && removed.head == Self.bytes)
		removed.close()

		// Another machine answers to the same name: what was kept of the first is not asked with.
		first.close()
		try await wait("the other machine") { remote.state == .online && remote.fileCache.folder.lastPathComponent == "machine-" + FileCache.hash("m2") }
		let elsewhere = remote.file(Self.path)
		try await wait("its file") { elsewhere.state == .whole }
		#expect(other.reads.map(\.have) == [nil] && elsewhere.head == Data(Self.bytes.reversed()))
		elsewhere.close()
		await remote.forget()
	}

	/// Two devices that drop the same pin drop that one: it goes by when it was pinned, not by its place.
	@Test func twoDevicesThatUnpinTheSamePinDropOne() async throws {
		let pc = FilePC(pins: [1, 2, 3])
		let (phone, mac) = (try await reached([link(pc)]), try await reached([link(pc)]))
		let pin = FollowPin(text: "Never push.", at: 1)
		async let one: Void = phone.unpin(pin, of: 7)
		async let other: Void = mac.unpin(pin, of: 7)
		_ = try await (one, other)
		#expect(pc.pins == [2, 3])
		await phone.forget()
		await mac.forget()
	}

	/// The memory the process holds now, where the system tells it.
	private static func resident() -> Int? {
		#if os(Linux)
			guard let status = try? String(contentsOfFile: "/proc/self/status", encoding: .utf8),
				let line = status.split(separator: "\n").first(where: { $0.hasPrefix("VmRSS:") }),
				let kilobytes = Int(line.split(separator: " ").dropFirst().first ?? "")
			else { return nil }
			return kilobytes * 1024
		#else
			return nil
		#endif
	}
}
