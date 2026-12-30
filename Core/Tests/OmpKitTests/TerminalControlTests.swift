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

	// One pane of several, and a command with its own targets: each on the pane, with the process it ran when asked,
	// also once it runs another.
	let (left, right) = (Screen(build.panes[0], in: remote, sizes: false), Screen(build.panes[1], in: remote, sizes: false))
	control.act(.closePane, on: right, of: build, open: { _ in }, own: { _ in })
	#expect(control.ending?.question == "Close this pane?" && control.ending?.window == false)
	var respawned = build.panes[1]
	respawned.pid = 999
	right.open(columns: 40, rows: 10)
	right.reopen(respawned)
	control.end(try #require(control.ending))
	control.act(TmuxKeys.action("kill-pane -a"), on: left, of: build, open: { _ in }, own: { _ in })
	control.end(try #require(control.ending))
	try await until("both commands") { link.sent(op: "terminal").count { $0["do"] as? String == "command" } == 2 }
	let commands = link.sent(op: "terminal").filter { $0["do"] as? String == "command" }.map { "\($0["command"]!) \(($0["pane"] as? [String: Any])?["id"] ?? "") \(($0["pane"] as? [String: Any])?["pid"] ?? "")" }
	// Each goes on its own: in either order.
	#expect(commands.sorted() == ["kill-pane -a a.1@1%2 102", "kill-pane a.1@1%3 103"])

	// A new window opens where tmux says it made it.
	left.open(columns: 40, rows: 10)
	var opened: [String] = []
	control.act(.newWindow("new-window"), on: left, of: build, open: { opened.append($0.id) }, own: { _ in })
	try await until("the new window") { !opened.isEmpty }
	#expect(opened == ["a.1@7"] && control.keys.notice == nil)
	await remote.forget()
}

/// What is typed after a command of the user's keys waits for the pane where tmux leaves the keys, and goes there once that
/// pane shows. It is not sent, and the user hears it, when the command fails, when the pane it was typed in changed, when
/// the keys went to another window, when the user went to another pane, or when the pane does not show. Nothing is taken
/// before the first picture, and keys typed before the user's keys were read go only where they were typed.
@Test @MainActor func typedAfterACommandGoesWhereTmuxLeftTheKeys() async throws {
	let (build, made) = (window("a.1", 1, panes: [2, 3]), window("a.1", 7, panes: [9]))
	let bindings = ##"{"prefix":"C-b","repeatTime":500,"keys":[{"key":"Right","command":"select-pane -R","repeat":false},{"key":"%","command":"split-window -h","repeat":false},{"key":"c","command":"new-window","repeat":false}]}"##
	let link = HandLink(first: [ready, #"{"t":"sessions","sessions":[]}"#, #"{"t":"terminals","terminals":[\#(build)]}"#]) { data in
		guard let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any], frame["do"] as? String == "bindings", let id = frame["id"] as? String else { return [] }
		return [#"{"t":"result","id":"\#(id)","data":\#(bindings)}"#]
	}
	let remote = computer(link)
	await remote.start()
	try await until("the terminals") { remote.terminals.count == 1 }
	let terminal = try #require(remote.terminals.first)
	let control = TerminalControl(remote: remote)
	await control.keys.load(for: terminal, from: remote)

	var screens = terminal.panes.map { Screen($0, in: remote, sizes: false) }
	var (focused, opened): ([String], [String]) = ([], [])
	let panes = TerminalControl.Panes { named in screens.first { $0.pane.named == named } } focus: { focused.append($0.pane.id) } act: { action, screen in
		control.act(action, on: screen, of: terminal, open: { opened.append($0.id) }, own: { _ in })
	}
	func picture(_ screen: Screen) throws {
		let view = try #require(screen.view)
		screen.apply(try JSONDecoder().decode(ScreenStep.self, from: Data(#"{"v":"\#(view)","n":1,"size":[40,10],"lines":[0,0]}"#.utf8)))
	}
	func type(_ inputs: [ScreenInput], in screen: Screen, with typing: TerminalControl? = nil) {
		for input in inputs { #expect((typing ?? control).type(input, in: screen, panes: panes)) }
	}
	/// What reached each view, as `view text`.
	func typed() -> [String] {
		link.frames.compactMap { frame in
			guard let view = frame["v"] as? String, let input = frame["input"] as? [[String: Any]] else { return nil }
			return "\(view) \(input.compactMap { $0["t"] as? String }.joined())"
		}
	}
	func commands() -> [(id: String, command: String)] {
		link.sent(op: "terminal").filter { $0["do"] as? String == "command" }.compactMap { frame in (frame["id"] as? String).map { ($0, frame["command"] as? String ?? "") } }
	}
	/// The next command, once it went out.
	func command(_ number: Int) async throws -> (id: String, command: String) {
		try await until("command \(number)") { commands().count == number }
		return commands()[number - 1]
	}
	func answer(_ id: String, pane: String, pid: Int, in window: String = "a.1@1") {
		link.give([#"{"t":"result","id":"\#(id)","data":{"terminal":"\#(window)","pane":{"id":"\#(pane)","pid":\#(pid)}}}"#])
	}
	let (left, right) = (screens[0], screens[1])

	// Before its first picture a pane takes nothing: the user has not seen what they would type into.
	for screen in screens { screen.open(columns: 40, rows: 10) }
	#expect(!control.type(.text("a"), in: left, panes: panes))
	for screen in screens { try picture(screen) }
	let r = try #require(right.view)

	// What follows a command waits for its answer, and goes to the pane tmux went to; the keyboard goes there too.
	type([.key("C-b"), .key("Right"), .text("l"), .text("s")], in: left)
	let first = try await command(1)
	#expect(first.command == "select-pane -R")
	try await Task.sleep(for: .milliseconds(100))
	#expect(typed().isEmpty)
	answer(first.id, pane: "a.1@1%3", pid: 103)
	try await until("the keys in the right pane") { typed() == ["\(r) l", "\(r) s"] }
	#expect(focused == ["a.1@1%3"])

	// A command that fails: what followed it is not sent, and the user hears why.
	type([.key("C-b"), .text("%"), .text("x")], in: right)
	link.give([#"{"t":"result","id":"\#(try await command(2).id)","error":"no space for new pane"}"#])
	try await until("the failure") { control.keys.notice == "Not sent: what was typed after split side by side, which failed: no space for new pane" }
	type([.text("y")], in: right)
	try await until("the next key") { typed().last == "\(r) y" }

	// The pane it was typed in was opened again meanwhile, as after a lost connection.
	type([.key("C-b"), .key("Right"), .text("z")], in: left)
	let third = try await command(3)
	left.reopen()
	answer(third.id, pane: "a.1@1%3", pid: 103)
	try await until("the change") { control.keys.notice == "Not sent: what was typed after go to a pane, since the pane changed meanwhile." }
	try picture(left)

	// tmux went to another window: it opens in the place of this one, and what followed is not sent.
	type([.key("C-b"), .text("c"), .text("v")], in: right)
	answer(try await command(4).id, pane: "a.1@7%9", pid: 109, in: "a.1@7")
	try await until("the other window") { control.keys.notice == "Not sent: what was typed while another window opened." }
	link.give([#"{"t":"terminals","changed":[\#(made)]}"#])
	try await until("the window opened") { opened == ["a.1@7"] }

	// The user went to another pane before tmux answered.
	type([.key("C-b"), .key("Right"), .text("w")], in: right)
	let fifth = try await command(5)
	control.moved()
	#expect(control.keys.notice == "Not sent: what was typed after go to a pane, since you went to another pane.")
	answer(fifth.id, pane: "a.1@1%3", pid: 103)
	type([.text("u")], in: right)
	try await until("the key after") { typed().last == "\(r) u" }

	// A split: what follows goes to the new pane once it shows.
	type([.key("C-b"), .text("%"), .text("k")], in: right)
	answer(try await command(6).id, pane: "a.1@1%9", pid: 109)
	let split = Screen(Terminal.Pane(id: "a.1@1%9", pid: 109, tty: "/dev/pts/9", active: true), in: remote, sizes: false)
	screens.append(split)
	split.open(columns: 40, rows: 10)
	try picture(split)
	let s = try #require(split.view)
	try await until("the keys in the new pane") {
		control.shows(split)
		return typed().last == "\(s) k"
	}
	#expect(focused.last == "a.1@1%9")

	// A pane that does not show in time.
	type([.key("C-b"), .text("%"), .text("n")], in: right)
	answer(try await command(7).id, pane: "a.1@1%10", pid: 110)
	try await until("the pane that did not show") { control.keys.notice == "Not sent: what was typed after split side by side, since its pane did not show." }

	// Keys typed before the user's keys were read go where they were typed, and only while that is as it was.
	let (early, late) = (TerminalControl(remote: remote), TerminalControl(remote: remote))
	type([.text("p")], in: right, with: early)
	type([.text("q")], in: left, with: late)
	left.reopen()
	try picture(left)
	await early.keys.load(for: terminal, from: remote)
	await late.keys.load(for: terminal, from: remote)
	try await until("the early key") { typed().last == "\(r) p" }
	#expect(late.keys.notice == "Not sent: the pane changed before your tmux keys were read.")
	#expect(!typed().contains { $0.hasSuffix(" x") || $0.hasSuffix(" z") || $0.hasSuffix(" v") || $0.hasSuffix(" w") || $0.hasSuffix(" n") || $0.hasSuffix(" q") })
	await remote.forget()
}
