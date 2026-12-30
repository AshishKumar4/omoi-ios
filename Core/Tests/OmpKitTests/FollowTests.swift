import Foundation
import OmpRpc
import Testing

@testable import OmpKit

private func listed(_ pid: Int) -> String {
	#"{"t":"sessions","sessions":[{"pid":\#(pid),"sessionId":"a","project":"/a","status":"idle","since":1,"runningAgents":0,"controllable":true}]}"#
}

/// A follow that keeps ending is not asked for again at once: the app went round at the speed of the link, about 150 %
/// of a core at rest. Answered and closed right away, each next follow waits twice as long as the one before.
@Test @MainActor func aFollowThatKeepsClosingIsNotAskedForAgainAtOnce() async throws {
	let link = HandLink(first: [ready, listed(7)]) { data in
		guard let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let pid = frame["s"] as? Int,
			let command = frame["f"] as? [String: Any], command["type"] as? String == "follow", let id = command["id"] as? String
		else { return [] }
		let snapshot = #"{"entries":[],"reset":true,"hasMore":false,"status":{"sessionId":"a"}}"#
		return [#"{"s":\#(pid),"f":{"type":"response","id":"\#(id)","command":"follow","success":true,"data":\#(snapshot)}}"#, #"{"t":"closed","pid":\#(pid)}"#]
	}
	let remote = computer(link)
	await remote.start()
	try await until("the list") { remote.isCurrent }
	_ = remote.session(7)
	try await until("the first follow") { !link.requests("follow").isEmpty }
	try await Task.sleep(for: .seconds(3))
	// The first, once after 2 s, and none more before 2 + 4 s; warming may have asked once before.
	#expect(link.requests("follow").count <= 3)
	await remote.forget()
}
