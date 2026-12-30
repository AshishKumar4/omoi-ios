import Foundation
import Testing

@testable import OmpKit

private func window(_ server: String, _ index: Int, name: String? = nil, command: String? = nil, panes: [Int]) -> String {
	let id = "\(server)@\(index)"
	let list = panes.enumerated().map { #"{"id":"\#(id)%\#($1)","pid":\#(100 + $1),"tty":"/dev/pts/\#($1)","active":\#($0 == 0)}"# }
	let named = name.map { #","name":"\#($0)""# } ?? ""
	let running = command.map { #","command":"\#($0)""# } ?? ""
	return #"{"id":"\#(id)","server":"\#(server)","group":"0","index":\#(index)\#(named)\#(running),"cwd":"/home/a","activeAt":\#(index),"layout":"a,80x24,0,0,1","panes":[\#(list.joined(separator: ","))]}"#
}

/// What a terminal's keys and menus ask of tmux: windows of their own server and session, a close of exactly what was
/// shown, and a new window opened by what tmux answered.
@Test @MainActor func aTerminalAsksForExactlyWhatWasShown() async throws {
	let (a0, a1, b0) = (window("a.1", 0, panes: [1]), window("a.1", 1, name: "build", command: "vim", panes: [2, 3]), window("b.2", 0, panes: [4]))
	let made = window("a.1", 7, panes: [9])
	let link = HandLink(first: [ready, #"{"t":"sessions","sessions":[]}"#, #"{"t":"terminals","terminals":[\#(a0),\#(a1),\#(b0)]}"#]) { data in
		guard let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let id = frame["id"] as? String else { return [] }
		guard let command = frame["command"] as? String, let pane = frame["pane"] as? [String: Any], let paneID = pane["id"] as? String, let pid = pane["pid"] as? Int else {
			return [#"{"t":"result","id":"\#(id)","data":{}}"#]
		}
		// The keys stay where they were.
		guard command.hasPrefix("new-window") else {
			let window = paneID.split(separator: "%")[0]
			return [#"{"t":"result","id":"\#(id)","data":{"terminal":"\#(window)","pane":{"id":"\#(paneID)","pid":\#(pid)}}}"#]
		}
		// tmux made a window, and has the keys there.
		return [#"{"t":"result","id":"\#(id)","data":{"terminal":"a.1@7","pane":{"id":"a.1@7%9","pid":109}}}"#, #"{"t":"terminals","changed":[\#(made)]}"#]
	}
	let remote = computer(link)
	await remote.start()
	try await until("the terminals") { remote.terminals.count == 3 }
	let control = TerminalControl(remote: remote)
	let terminal = { (id: String) in try #require(remote.terminals.first { $0.id == id }) }

	// Next and previous stay within the session of the same server: b.2 has a session 0 as well.
	#expect(control.window(.nextWindow, from: try terminal("a.1@0"))?.id == "a.1@1")
	#expect(control.window(.previousWindow, from: try terminal("a.1@0"))?.id == "a.1@1")
	#expect(control.window(.window(0), from: try terminal("b.2@0"))?.id == "b.2@0")
	#expect(control.window(.nextWindow, from: try terminal("b.2@0")) == nil)

	// Closing names what runs, and closes the panes that were shown, each with its process.
	let build = try terminal("a.1@1")
	control.askToClose(build)
	let ending = try #require(control.ending)
	#expect(ending.question == "Close build? vim runs in it." && ending.window)
	control.end(ending)
	try await until("the close") { link.sent(op: "terminal").contains { $0["do"] as? String == "close" } }
	let close = try #require(link.sent(op: "terminal").first { $0["do"] as? String == "close" })
	#expect(close["terminal"] as? String == "a.1@1")
	#expect((close["panes"] as? [[String: Any]])?.map { "\($0["id"]!) \($0["pid"]!)" } == ["a.1@1%2 102", "a.1@1%3 103"])

	// One pane of several, and a command with its own targets: each on the pane, with its process.
	let (left, right) = (Screen(build.panes[0], in: remote, sizes: false), Screen(build.panes[1], in: remote, sizes: false))
	control.act(.closePane, on: right, of: build, open: { _ in }, own: { _ in })
	#expect(control.ending?.question == "Close this pane?" && control.ending?.window == false)
	control.end(try #require(control.ending))
	control.act(TmuxKeys.action("kill-pane -a"), on: left, of: build, open: { _ in }, own: { _ in })
	control.end(try #require(control.ending))
	try await until("both commands") { link.sent(op: "terminal").count { $0["do"] as? String == "command" } == 2 }
	let commands = link.sent(op: "terminal").filter { $0["do"] as? String == "command" }.map { "\($0["command"]!) \(($0["pane"] as? [String: Any])?["id"] ?? "") \(($0["pane"] as? [String: Any])?["pid"] ?? "")" }
	// Each goes on its own: in either order.
	#expect(commands.sorted() == ["kill-pane -a a.1@1%2 102", "kill-pane a.1@1%3 103"])

	// A new window opens where tmux says it made it.
	var opened: [String] = []
	control.act(.newWindow("new-window"), on: left, of: build, open: { opened.append($0.id) }, own: { _ in })
	try await until("the new window") { !opened.isEmpty }
	#expect(opened == ["a.1@7"] && control.keys.notice == nil)
	await remote.forget()
}
