import Foundation
import OmpRpc
import Synchronization
import Testing

@testable import OmpKit

/// The files of a computer as the apps read them: in pieces, put together in order; kept, and asked for again with the
/// size and time of what is kept, so that nothing comes twice; read again by themselves when the computer tells of a
/// change; and the computer's pings answered, so that it shares the line.
@MainActor struct FilesTests {
	/// A computer with one file, which the test changes: it answers reads as the service does.
	private final class Computer: Sendable {
		private struct State {
			var bytes = Data((0..<70_000).map { UInt8($0 % 251) })
			var mtime = 1_000.5
			/// What each read carried of the copy the app keeps.
			var asked: [String?] = []
			var pongs: [Int] = []
		}

		private let state = Mutex(State())
		static let path = "/home/a/report.pdf"

		var bytes: Data { state.withLock { $0.bytes } }
		var asked: [String?] { state.withLock { $0.asked } }
		var pongs: [Int] { state.withLock { $0.pongs } }

		func change() {
			state.withLock {
				$0.bytes = Data("changed".utf8)
				$0.mtime += 1
			}
		}

		var changed: String { state.withLock { #"{"t":"changed","path":"\#(Self.path)","kind":"file","size":\#($0.bytes.count),"mtime":\#($0.mtime)}"# } }

		func answer(_ sent: Data) -> [String] {
			guard let request = try? JSONSerialization.jsonObject(with: sent) as? [String: Any], let op = request["op"] as? String else { return [] }
			let id = request["id"] as? String ?? ""
			switch op {
			case "pong":
				state.withLock { $0.pongs.append(request["n"] as? Int ?? -1) }
				return []
			case "watch", "unwatch": return [#"{"t":"result","id":"\#(id)","data":{}}"#]
			case "read":
				return state.withLock { state in
					let have = request["have"] as? [String: Any]
					state.asked.append(have.map { "\($0["size"] ?? "")@\($0["mtime"] ?? "")" })
					let head = #""t":"read","id":"\#(id)","path":"\#(Self.path)","kind":"file","size":\#(state.bytes.count),"mtime":\#(state.mtime)"#
					if (have?["size"] as? Int) == state.bytes.count, (have?["mtime"] as? Double) == state.mtime { return ["{\(head),\"same\":true,\"end\":true}"] }
					// In pieces of 30000 bytes, as the service cuts them at the pace of the line.
					let pieces = stride(from: 0, to: state.bytes.count, by: 30_000).map { at in
						let piece = state.bytes[at..<min(at + 30_000, state.bytes.count)]
						let end = at + piece.count >= state.bytes.count ? #","end":true"# : ""
						return #"{"t":"read","id":"\#(id)","at":\#(at),"data":"\#(piece.base64EncodedString())"\#(end)}"#
					}
					return ["{\(head)}"] + pieces
				}
			default: return []
			}
		}
	}

	private func wait(_ what: String, for condition: () -> Bool) async throws {
		let end = Date.now.addingTimeInterval(10)
		while !condition() {
			guard Date.now < end else { throw LinkError.refused("Timed out waiting for \(what)") }
			try await Task.sleep(for: .milliseconds(10))
		}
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

	@Test func aFileComesInPiecesIsKeptAndReadAgainOnlyOnceItChanged() async throws {
		let computer = Computer()
		let link = HandLink(first: [#"{"t":"ready","name":"pc","v":1,"features":["files"],"home":"/home/a"}"#, #"{"t":"sessions","sessions":[]}"#]) { computer.answer($0) }
		let remote = Remote(name: "pc", copy: "files-test-\(UUID().uuidString)", connection: Connection(watching: []) { link })
		await remote.start()
		try await wait("the computer") { remote.state == .online && remote.features.contains("files") }
		// The app says it answers pings, and answers each as it reads it.
		try await wait("the first pong") { computer.pongs == [0] }
		link.give([#"{"t":"ping","n":7}"#])
		try await wait("the pong of the ping") { computer.pongs == [0, 7] }

		let first = remote.file(Computer.path)
		try await wait("the whole file") { first.state == .whole }
		#expect(first.data == computer.bytes)
		#expect(first.url.map { (try? Data(contentsOf: $0)) == computer.bytes } == true)

		// Opened again, it is asked for with what the app keeps, and none of its bytes come again.
		let again = remote.file(Computer.path)
		try await wait("the file again") { again.state == .whole }
		#expect(again.data == computer.bytes)
		#expect(computer.asked == [nil, "70000@1000.5"])

		// Changed on the computer: a file that shows is read again by itself, with what the app keeps.
		computer.change()
		link.give([computer.changed])
		try await wait("the new state") { first.data == Data("changed".utf8) }
		#expect(first.version == 2)
		#expect(computer.asked.count >= 3 && computer.asked[2] == "70000@1000.5")
		first.close()
		again.close()
		await remote.forget()
	}
}
