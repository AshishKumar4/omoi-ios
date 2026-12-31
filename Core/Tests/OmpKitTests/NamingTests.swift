import Foundation
import Testing

@testable import OmpKit

/// A session is named by hand, itself where it takes a name live, then its tmux window, which every list follows; one of
/// an older omp outside tmux cannot be, nor one that shows another conversation than it was asked about.
@Test @MainActor func aSessionIsNamedThroughItsWindowAndItself() async throws {
	let pane = #"{"id":"a.1@1%2","pid":102,"tty":"/dev/pts/2","active":true}"#
	let window = #"{"id":"a.1@1","server":"a.1","group":"0","index":1,"cwd":"/home/a","activeAt":1,"layout":"a,80x24,0,0,1","panes":[\#(pane)]}"#
	func session(_ pid: Int, tty: String?, canName: Bool) -> String {
		let on = tty.map { #""tty":"\#($0)","# } ?? ""
		return #"{"pid":\#(pid),"sessionId":"c\#(pid)",\#(on)"project":"/a","status":"idle","since":1,"runningAgents":0,"canName":\#(canName),"controllable":true}"#
	}
	let sessions = [session(7, tty: "/dev/pts/2", canName: true), session(8, tty: nil, canName: false), session(9, tty: nil, canName: true)]
	let link = HandLink(first: [ready, #"{"t":"sessions","sessions":[\#(sessions.joined(separator: ","))]}"#, #"{"t":"terminals","terminals":[\#(window)]}"#]) { data in
		guard let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
		if let id = frame["id"] as? String { return [#"{"t":"result","id":"\#(id)","data":{}}"#] }
		guard let pid = frame["s"] as? Int, let command = frame["f"] as? [String: Any], let id = command["id"] as? String, let type = command["type"] as? String else { return [] }
		return [#"{"s":\#(pid),"f":{"type":"response","id":"\#(id)","command":"\#(type)","success":true}}"#]
	}
	let remote = computer(link)
	await remote.start()
	try await until("the sessions and the window") { remote.sessions.count == 3 && remote.terminals.count == 1 }
	let named = { (pid: Int) in try #require(remote.sessions.first { $0.pid == pid }) }
	// Each with the conversation it was asked about: the session refuses it while it shows another.
	let names = { link.sessionFrames.filter { $0["type"] as? String == "name_session" }.compactMap { frame in (frame["name"] as? String).map { "\($0) in \(frame["sessionId"] as? String ?? "?")" } } }

	// In its window: the session itself takes the name, then the window.
	try await remote.name(try named(7), "  harbor ")
	#expect(link.sent(op: "terminal").map { [$0["do"] as? String, $0["terminal"] as? String, $0["name"] as? String] } == [["rename", "a.1@1", "harbor"]])
	#expect(names() == ["harbor in c7"])
	// Outside tmux, one that takes a name live is named itself, an empty name too; an older one cannot be.
	try await remote.name(try named(9), "")
	#expect(names() == ["harbor in c7", " in c9"])
	await #expect(throws: Remote.Unnamed.older) { try await remote.name(try named(8), "x") }
	// Asked about a conversation it no longer shows, nothing is named.
	var moved = try named(7)
	moved.sessionId = "c-before"
	await #expect(throws: Remote.Unnamed.moved) { try await remote.name(moved, "y") }
	#expect(link.sent(op: "terminal").count == 1 && names().count == 2)
	await remote.forget()
}
