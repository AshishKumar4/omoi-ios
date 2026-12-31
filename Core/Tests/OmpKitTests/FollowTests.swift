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

/// Left and opened again, a session is there at once with all it held, also what the kept copy has no room for, and asks
/// for what came since: the user goes back and forth between two conversations, and neither is built anew.
@Test @MainActor func aSessionOpenedAgainIsThereAtOnceAsItWasLeft() async throws {
	let entries = (1...100).map { #"{"type":"message","id":"e\#($0)","message":{"role":"user","content":[{"type":"text","text":"\#($0)"}]}}"# }.joined(separator: ",")
	let link = HandLink(first: [ready, listed(7)]) { data in
		guard let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let pid = frame["s"] as? Int,
			let command = frame["f"] as? [String: Any], command["type"] as? String == "follow", let id = command["id"] as? String
		else { return [] }
		let isNew = command["after"] == nil
		let snapshot = #"{"entries":[\#(isNew ? entries : "")],"reset":\#(isNew),"hasMore":false,"leaf":"e100","status":{"sessionId":"a"}}"#
		return [#"{"s":\#(pid),"f":{"type":"response","id":"\#(id)","command":"follow","success":true,"data":\#(snapshot)}}"#]
	}
	let remote = computer(link)
	// None stays followed: as one shown longer ago than those that do.
	remote.mostFollowed = 0
	await remote.start()
	try await until("the list") { remote.isCurrent }
	let session = remote.session(7)
	try await until("the conversation") { session.isCurrent && session.entries.count == 100 }
	await remote.close(session)
	#expect(!session.isCurrent)
	let asked = link.requests("follow").count

	let again = remote.session(7)
	#expect(again.entries.count == 100)
	#expect(again.turns.count == 100)
	try await until("what came since") { again.isCurrent }
	#expect(again.entries.count == 100)
	#expect(link.requests("follow").count == asked + 1)
	#expect(link.sessionFrames.last { $0["type"] as? String == "follow" }?["after"] as? String == "e100")
	await remote.forget()
}

/// The user goes back and forth between sessions: one shown a moment ago goes on being followed, out of sight, and is
/// there as it is now when it is opened again, with nothing to wait for. Of more than stay followed, the one shown
/// longest ago is let go.
@Test @MainActor func theSessionsShownLastStayAsTheyAreNow() async throws {
	let listed = (7...9).map { #"{"pid":\#($0),"sessionId":"\#($0)","project":"/a","status":"idle","since":\#($0),"runningAgents":0,"controllable":true}"# }.joined(separator: ",")
	let link = HandLink(first: [ready, #"{"t":"sessions","sessions":[\#(listed)]}"#]) { data in
		guard let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let pid = frame["s"] as? Int,
			let command = frame["f"] as? [String: Any], command["type"] as? String == "follow", let id = command["id"] as? String
		else { return [] }
		return [#"{"s":\#(pid),"f":{"type":"response","id":"\#(id)","command":"follow","success":true,"data":{"entries":[],"reset":true,"hasMore":false,"status":{"sessionId":"\#(pid)"}}}}"#]
	}
	let remote = computer(link)
	remote.mostFollowed = 2
	await remote.start()
	try await until("the list") { remote.isCurrent }
	let first = remote.session(7)
	try await until("the first") { remote.freshness(of: first).isLive }
	let second = remote.session(8)
	await remote.close(first)
	try await until("the second") { remote.freshness(of: second).isLive }

	link.give([#"{"s":7,"f":{"type":"entry","entry":{"type":"message","id":"e1","message":{"role":"assistant","content":[{"type":"text","text":"meanwhile"}]}}}}"#])
	try await until("what came out of sight") { first.entryCount == 1 }
	let asked = link.requests("follow").count
	#expect(remote.session(7) === first && remote.freshness(of: first).isLive && first.entryCount == 1)
	#expect(link.requests("follow").count == asked)

	await remote.close(second)
	let third = remote.session(9)
	try await until("the third, and the second let go") { remote.freshness(of: third).isLive && remote.open[8] == nil }
	#expect(remote.open[7] === first && !second.isCurrent)
	await remote.forget()
}
