import Foundation
import OmpRpc
import Synchronization
import Testing

@testable import OmpKit

/// What is pinned for the agents of a session (`/keep`): offered only where the session lists the command, sent as a
/// typed command goes, and shown from its status. Unpinning goes through the computer (`FilesTests`).
@MainActor struct PinsTests {
	/// A session of an omp that pins: it answers its follow with two pins, lists `/keep`, and takes each command.
	private static func session(keeps: Bool) -> @Sendable (Data) -> [String] {
		{ data in
			guard let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let pid = frame["s"] as? Int,
				let command = frame["f"] as? [String: Any], let id = command["id"] as? String
			else { return [] }
			let answer = { (type: String, data: String) in #"{"s":\#(pid),"f":{"type":"response","id":"\#(id)","command":"\#(type)","success":true,"data":\#(data)}}"# }
			switch command["type"] as? String {
			case "follow":
				return [answer("follow", #"{"entries":[],"reset":true,"hasMore":false,"status":{"sessionId":"a","pins":[{"text":"Never push.\nAsk first.","at":1},{"text":"Tests first.","at":2}]}}"#)]
			case "get_available_commands":
				return [answer("get_available_commands", #"{"commands":[{"name":"compact","source":"builtin"}\#(keeps ? #",{"name":"keep","source":"builtin"}"# : "")]}"#)]
			// A builtin command asks no agent, as the session answers it.
			case "prompt": return [answer("prompt", #"{"agentInvoked":false}"#)]
			default: return []
			}
		}
	}

	@Test func aSelectionIsPinnedOnlyWhereTheSessionKeeps() async throws {
		for keeps in [false, true] {
			let link = HandLink(first: [ready, #"{"t":"sessions","sessions":[{"pid":7,"sessionId":"a","project":"/a","status":"idle","since":1,"runningAgents":0,"controllable":true}]}"#], respond: Self.session(keeps: keeps))
			let remote = computer(link)
			await remote.start()
			try await until("the list") { remote.isCurrent }
			let session = remote.session(7)
			try await until("the session") { session.isCurrent }
			await session.learnCommands()
			#expect(session.canPin == keeps)
			#expect(session.pins.map(\.text) == ["Never push.\nAsk first.", "Tests first."])
			guard keeps else {
				await remote.forget()
				continue
			}

			session.pin("Pool per file.\nNot shared.")
			try await until("the pin") { link.prompts.contains("/keep Pool per file.\nNot shared.") }
			await remote.forget()
		}
	}
}
