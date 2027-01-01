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

/// What a terminal's keys and menus ask of tmux: windows of their own server and session, and a close of exactly what was
/// shown. A key of the user's tmux keys runs nothing on a PC without the input stream, and says why.
@Test @MainActor func aTerminalAsksForExactlyWhatWasShown() async throws {
	let (a0, a1, b0) = (window("a.1", 0, panes: [1]), window("a.1", 1, name: "build", command: "vim", panes: [2, 3]), window("b.2", 0, panes: [4]))
	let link = HandLink(first: [ready, #"{"t":"sessions","sessions":[]}"#, #"{"t":"terminals","terminals":[\#(a0),\#(a1),\#(b0)]}"#]) { data in
		guard let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let id = frame["id"] as? String else { return [] }
		return [#"{"t":"result","id":"\#(id)","data":{}}"#]
	}
	let remote = computer(link)
	await remote.start()
	try await until("the terminals") { remote.terminals.count == 3 }
	let control = TerminalControl(remote: remote)
	let terminal = { (id: String) in try #require(remote.terminals.first { $0.id == id }) }

	// Next and previous stay within the session of the same server: b.2 has a session 0 as well.
	#expect(control.window(.window(.next), from: try terminal("a.1@0"))?.id == "a.1@1")
	#expect(control.window(.window(.previous), from: try terminal("a.1@0"))?.id == "a.1@1")
	#expect(control.window(.window(.number(0)), from: try terminal("b.2@0"))?.id == "b.2@0")
	#expect(control.window(.window(.next), from: try terminal("b.2@0")) == nil)

	// Closing names what runs, and closes the panes that were shown, each with its process.
	let build = try terminal("a.1@1")
	control.askToClose(build)
	let ending = try #require(control.ending)
	#expect(ending.question == "Close build? vim runs in it.")
	control.end(ending)
	try await until("the close") { link.sent(op: "terminal").contains { $0["do"] as? String == "close" } }
	let close = try #require(link.sent(op: "terminal").first { $0["do"] as? String == "close" })
	#expect(close["terminal"] as? String == "a.1@1")
	#expect((close["panes"] as? [[String: Any]])?.map { "\($0["id"]!) \($0["pid"]!)" } == ["a.1@1%2 102", "a.1@1%3 103"])

	// A pane that shows another process than the list has: nothing is asked.
	control.ending = nil
	var respawned = build.panes[1]
	respawned.pid = 999
	let right = Screen(respawned, in: remote, sizes: false)
	// Shown anywhere here, also when the question comes from a list.
	right.open(columns: 80, rows: 24)
	control.askToClose(build)
	#expect(control.ending == nil && control.keys.notice == "This terminal runs something else now. Look at it again before you close it.")

	// The user's tmux keys run nothing on the PC: closing, commands, new windows, renaming.
	for action in [TmuxKeys.Action.closePane, .closeWindow, TmuxKeys.action("kill-pane -a"), .tmux("split-window -h"), .newWindow("new-window"), .rename] {
		control.keys.say(nil)
		control.act(action, on: right, of: build, open: { _ in Issue.record("no window opens") }, own: { _ in Issue.record("nothing of the app's") })
		#expect(control.keys.notice == "Your tmux keys work here after the next omp update on the PC." && control.ending == nil && control.renaming == nil)
	}
	try await Task.sleep(for: .milliseconds(50))
	#expect(link.sent(op: "terminal").count { $0["do"] as? String != "close" } == 0)
	await remote.forget()
}

/// What is typed goes only to the pane and the process it was typed in, and waits for its first picture. Keys that waited
/// for the user's keys go in their order as far as the first key the app acts on; the prefix starts anew at each
/// connection.
@Test @MainActor func typingGoesOnlyWhereItWasTyped() async throws {
	let build = window("a.1", 1, panes: [2, 3])
	let bindings = ##"{"prefix":"C-b","repeatTime":500,"keys":[{"key":"Right","command":"select-pane -R","repeat":false},{"key":"%","command":"split-window -h","repeat":false}]}"##
	let link = HandLink(first: [ready, #"{"t":"sessions","sessions":[]}"#, #"{"t":"terminals","terminals":[\#(build)]}"#]) { data in
		guard let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any], frame["do"] as? String == "bindings", let id = frame["id"] as? String else { return [] }
		return [#"{"t":"result","id":"\#(id)","data":\#(bindings)}"#]
	}
	let remote = computer(link)
	await remote.start()
	try await until("the terminals") { remote.terminals.count == 1 }
	let terminal = try #require(remote.terminals.first)
	let (left, right) = (Screen(terminal.panes[0], in: remote, sizes: false), Screen(terminal.panes[1], in: remote, sizes: false))
	func picture(_ screen: Screen) throws {
		let view = try #require(screen.view)
		screen.apply(try JSONDecoder().decode(ScreenStep.self, from: Data(#"{"v":"\#(view)","n":1,"size":[40,10],"lines":[0,0]}"#.utf8)))
	}
	var acts: [TmuxKeys.Action] = []
	func type(_ inputs: [ScreenInput], in screen: Screen, with control: TerminalControl) {
		for input in inputs { #expect(control.type(input, in: screen, act: { action, _ in acts.append(action) })) }
	}
	/// What reached each view, as `view text`.
	func typed() -> [String] {
		link.frames.compactMap { frame in
			guard let view = frame["v"] as? String, let input = frame["input"] as? [[String: Any]] else { return nil }
			return "\(view) \(input.compactMap { $0["t"] as? String }.joined())"
		}
	}
	let control = TerminalControl(remote: remote)
	await control.keys.load(for: terminal, from: remote)

	// Typed before its first picture, it goes with it; before the pane is opened, nothing takes it.
	#expect(!control.type(.text("a"), in: left, act: { _, _ in }))
	for screen in [left, right] { screen.open(columns: 40, rows: 10) }
	type([.text("e")], in: left, with: control)
	#expect(typed().isEmpty)
	for screen in [left, right] { try picture(screen) }
	let (l, r) = (try #require(left.view), try #require(right.view))
	type([.text("a"), .key("C-b"), .key("Right"), .text("b")], in: left, with: control)
	try await until("the keys") { typed() == ["\(l) e", "\(l) a", "\(l) b"] }
	#expect(acts == [.pane(.side(.right))])

	// A prefix typed before the connection changed is not one after it.
	type([.key("C-b")], in: left, with: control)
	#expect(control.keys.isPrefixed)
	await control.keys.load(for: terminal, from: remote)
	#expect(!control.keys.isPrefixed)

	// From a key on that could be the prefix, what is typed before the keys were read waits for them, also while the view
	// opens again: in its order up to the key the app acts on; what came after that is not sent.
	let (early, changed) = (TerminalControl(remote: remote), TerminalControl(remote: remote))
	acts = []
	type([.text("c"), .key("C-b"), .key("Right"), .text("x")], in: left, with: early)
	type([.text("q"), .key("C-c")], in: right, with: changed)
	left.reopen()
	try picture(left)
	// The pane runs something else by then: nothing of it goes there.
	var respawned = terminal.panes[1]
	respawned.pid = 999
	right.reopen(respawned)
	try picture(right)
	await early.keys.load(for: terminal, from: remote)
	await changed.keys.load(for: terminal, from: remote)
	try await until("the text before") { typed().suffix(2).sorted() == ["\(l) c", "\(r) q"].sorted() }
	#expect(acts == [.pane(.side(.right))] && early.keys.notice == "Not sent: what you typed after that key, before your tmux keys were read.")
	#expect(changed.keys.notice == "Not sent: the pane changed before your tmux keys were read.")
	#expect(!typed().contains { $0.hasSuffix(" x") })

	// Opened anew meanwhile, at another prompt: what waited for the keys was not for that one.
	for (now, isSent, isAway) in [("Password: ", true, true), ("$ ", false, true), ("Password: ", true, false), ("$ ", false, false)] {
		let asks = Screen(terminal.panes[0], in: remote, sizes: false)
		func shows(_ text: String) throws {
			let view = try #require(asks.view)
			asks.apply(try JSONDecoder().decode(ScreenStep.self, from: Data(#"{"v":"\#(view)","n":1,"size":[40,10],"lines":[0,0],"rows":[[0,["\#(text)"]]],"cursor":[0,\#(text.count),0,true]}"#.utf8)))
		}
		asks.open(columns: 40, rows: 10)
		try shows("Password: ")
		let slow = TerminalControl(remote: remote)
		// Typed before the connection went, or once it was back and the picture was not.
		if isAway { type([.key("C-u"), .text("hunter2")], in: asks, with: slow) }
		asks.disconnected()
		asks.connected()
		if !isAway { type([.key("C-u"), .text("hunter2")], in: asks, with: slow) }
		try shows(now)
		await slow.keys.load(for: terminal, from: remote)
		let view = try #require(asks.view)
		if isSent { try await until("what waited") { typed().contains("\(view) hunter2") } } else { #expect(slow.keys.notice == "Not sent: the pane changed before your tmux keys were read.") }
		#expect(typed().contains("\(view) hunter2") == isSent)
		asks.close()
	}
	await remote.forget()
}

/// A view that follows goes on with the pane tmux made active when its own ends: its next step names it, with its
/// screen, and what is typed goes there; what the computer dropped meanwhile is told. One that does not, asks nothing.
@Test @MainActor func aFollowingViewGoesOnWithTheActivePane() async throws {
	let link = HandLink(first: [ready])
	let remote = computer(link)
	await remote.start()
	try await until("the start") { remote.state == .online }
	let pane = Terminal.Pane(id: "%1", pid: 101, tty: "/dev/pts/1", active: true)
	let screen = Screen(pane, in: remote, sizes: false, follows: true)
	screen.open(columns: 20, rows: 2)
	let plain = Screen(pane, in: remote, sizes: false)
	plain.open(columns: 20, rows: 2)
	try await until("the openings") { link.sent(op: "view").count == 2 }
	// Each view sends in its own order: they are told apart by their names.
	let view = try #require(screen.view)
	let openings = Dictionary(uniqueKeysWithValues: link.sent(op: "view").compactMap { frame in (frame["v"] as? String).map { ($0, frame) } })
	let other = try #require(plain.view)
	#expect(openings[view]?["follows"] as? Bool == true && openings[other] != nil && openings[other]?["follows"] == nil)
	link.give([#"{"v":"\#(view)","n":1,"size":[20,2],"rows":[[0,["one"]]]}"#])
	try await until("the first screen") { screen.hasShown && screen.lines.first?.text == "one" }
	link.give([#"{"v":"\#(view)","n":2,"size":[20,2],"rows":[[0,["two"]]],"pane":{"id":"%2","pid":102},"lost":true}"#])
	try await until("the next pane") { screen.pane.named == Terminal.Pane.Named(id: "%2", pid: 102) }
	#expect(screen.lines.first?.text == "two" && screen.dropped == 1 && screen.ended == nil)
	await remote.forget()
}
