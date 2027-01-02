import Foundation
import Testing

@testable import OmpKit

/// Steps of a screen in the shapes of the contract: cells of one code point or of several, wide cells, styles before
/// their use, lines that scroll into history, history that tmux numbers anew, and the end.
@Test @MainActor func stepsDrawTheScreenAndItsHistory() throws {
	let remote = Remote(name: "test", copy: "screen-test-\(UUID().uuidString)", connection: Connection(watching: []) { throw LinkError.disconnected })
	let pane = try JSONDecoder().decode(Terminal.Pane.self, from: Data(#"{"id":"%1","pid":10,"tty":"/dev/pts/1","active":true}"#.utf8))
	let screen = Screen(pane, in: remote, sizes: true)
	var changes: [Screen.Change] = []
	screen.onChange = { changes.append($0) }
	screen.open(columns: 10, rows: 3)
	let view = try #require(screen.view)
	func step(_ json: String) throws {
		let step = try JSONDecoder().decode(ScreenStep.self, from: Data(json.replacing("VIEW", with: view).utf8))
		#expect(remote.screens[view] === screen)
		screen.apply(step)
	}

	try step(##"{"v":"VIEW","n":1,"size":[10,3],"styles":{"1":{"f":1,"a":"bu","l":3},"2":{"w":2,"b":"#102030"}},"rows":[[0,["ab",1,"cd"]],[1,[["e\u0301","x"],0,"界",2]],[2,["wrapped on"],true]],"cursor":[2,10,6,true],"modes":{"mouse":"drag"},"lines":[0,0]}"##)
	#expect(screen.columns == 10 && screen.rows == 3 && changes.last?.all == true)
	#expect(screen.lines[0].text == "abcd" && screen.lines[0].runs.map(\.style) == [1, 0])
	#expect(screen.lines[1].runs[0].cells == 2 && screen.lines[1].runs[0].clusters == [2, 1] && screen.lines[1].runs[1].cells == 1)
	#expect(screen.styles[1]?.traits == [.bold, .underline] && screen.styles[1]?.underlineShape == 3 && screen.styles[1]?.foreground == .index(1))
	#expect(screen.styles[2]?.width == 2 && screen.styles[2]?.background == .rgb(0x102030))
	#expect(screen.lines[2].wrapped && screen.cursor == ScreenStep.Cursor(y: 2, x: 10, shape: 6, visible: true) && screen.modes.mouse == .drag)

	// One line up: on the normal screen the first one is history now, by its number.
	let first = screen.lines[0]
	try step(#"{"v":"VIEW","n":2,"scroll":1,"rows":[[2,["new"]]],"lines":[0,1]}"#)
	#expect(screen.history[0] == first && screen.lines[0].text == "e\u{301}x界" && screen.lines[2].text == "new" && screen.top == 1)
	#expect(changes.last?.scrolled == 1 && changes.last?.rows == [2])

	// tmux wrapped its history anew: what was kept below the oldest line is gone.
	try step(#"{"v":"VIEW","n":3,"lines":[5,6],"sizes":false}"#)
	#expect(screen.history.isEmpty && screen.first == 5 && screen.top == 6 && !screen.sizes)

	// On the alternate screen lines that scroll away do not become history.
	try step(#"{"v":"VIEW","n":4,"modes":{"alternate":true},"scroll":2}"#)
	#expect(screen.history.isEmpty && screen.modes.mouse == nil && screen.lines[0].text == "new")

	try step(#"{"v":"VIEW","n":5,"end":"closed"}"#)
	#expect(screen.ended == "closed" && screen.view == nil && remote.screens[view] == nil)
	screen.send([.text("too late")])
}


/// What a selection copies and a search finds is what the columns show: a wide cell takes two, a line that goes on in
/// the next joins it, and nothing trails.
@Test @MainActor func theTextIsWhatTheColumnsShow() throws {
	let remote = Remote(name: "test", copy: "screen-test-\(UUID().uuidString)", connection: Connection(watching: []) { throw LinkError.disconnected })
	let pane = try JSONDecoder().decode(Terminal.Pane.self, from: Data(#"{"id":"%1","pid":10,"tty":"/dev/pts/1","active":true}"#.utf8))
	let screen = Screen(pane, in: remote, sizes: true)
	screen.open(columns: 12, rows: 3)
	let view = try #require(screen.view)
	let step = ##"{"v":"VIEW","n":1,"size":[12,3],"styles":{"2":{"w":2}},"rows":[[0,["ls ~/work/shop  "]],[1,["a ",0,"界",2,"b Shop"]],[2,["goes on"],true]],"lines":[0,0]}"##
	screen.apply(try JSONDecoder().decode(ScreenStep.self, from: Data(step.replacing("VIEW", with: view).utf8)))

	#expect(screen.cells(1) == ["a", " ", "界", "", "b", " ", "S", "h", "o", "p"])
	#expect(screen.word(at: .init(line: 0, column: 6)) == (.init(line: 0, column: 3), .init(line: 0, column: 14)))
	#expect(screen.text(from: .init(line: 0, column: 3), to: .init(line: 0, column: 14)) == "~/work/shop")
	// Line 1 goes on in line 2: no break between them, and its spaces stay.
	#expect(screen.text(from: .init(line: 0, column: 0), to: .init(line: 2, column: 7)) == "ls ~/work/shop\na 界b Shopgoes on")
	// Found where it stands, past the wide cell, in any case.
	#expect(screen.find("shop") == [.init(line: 0, column: 10): 4, .init(line: 1, column: 6): 4])
	#expect(screen.find("界b") == [.init(line: 1, column: 2): 3])
	#expect(screen.shownText == "ls ~/work/shop\na 界b Shop\ngoes on")
	// Without a connection what is typed waits, and a click is for what shows: it does not.
	#expect(!screen.takesInput && screen.send([.text("x")]) && !screen.send([.mouse("press", "left", 0, 0, "")]))
}

/// A window the phone only looks at gets the phone's size only when asked, and gives it back at the next opening: a
/// lost connection or the background give it back. What is typed before the first picture goes out with it, in its order.
@Test @MainActor func aSizeTakenIsGivenBackAtTheNextOpening() async throws {
	let link = HandLink(first: [ready, #"{"t":"sessions","sessions":[]}"#])
	let remote = computer(link)
	await remote.start()
	try await until("the list") { remote.isCurrent }
	let pane = try JSONDecoder().decode(Terminal.Pane.self, from: Data(#"{"id":"s@1%1","pid":10,"tty":"/dev/pts/1","active":true}"#.utf8))
	let screen = Screen(pane, in: remote, sizes: false)
	screen.open(columns: 40, rows: 20)
	screen.takeSize()
	#expect(screen.sizes)
	#expect(!screen.takesInput && screen.send([.text("early")]))
	let view = try #require(screen.view)
	screen.apply(try JSONDecoder().decode(ScreenStep.self, from: Data(#"{"v":"\#(view)","n":1,"size":[40,20],"lines":[0,0]}"#.utf8)))
	for text in ["a", "b", "c"] { #expect(screen.send([.text(text)])) }
	screen.reopen()
	#expect(!screen.sizes)
	try await until("the frames") { link.sent(op: "view").count == 2 }
	#expect(link.sent(op: "view").map { $0["sizes"] as? Bool } == [false, false])
	let typed = link.frames.compactMap { (($0["input"] as? [[String: Any]])?.first?["t"] as? String) }
	#expect(typed == ["early", "a", "b", "c"])
	await remote.forget()
}

/// What is typed while the connection is away goes once the pane shows the same process again, in its order; for another
/// process, after the pane ended, where the cursor stands at something else by then, or from a view closed meanwhile, it goes
/// nowhere, and the user hears it.
@Test @MainActor func typingWaitsForThePaneItWasFor() async throws {
	let link = HandLink(first: [ready, #"{"t":"sessions","sessions":[]}"#])
	let remote = computer(link)
	await remote.start()
	try await until("the list") { remote.isCurrent }
	let pane = try JSONDecoder().decode(Terminal.Pane.self, from: Data(#"{"id":"s@1%1","pid":10,"tty":"/dev/pts/1","active":true}"#.utf8))
	let screen = Screen(pane, in: remote, sizes: false)
	func picture(_ more: String = "") throws {
		let view = try #require(screen.view)
		screen.apply(try JSONDecoder().decode(ScreenStep.self, from: Data(#"{"v":"\#(view)","n":1,"size":[40,20],"lines":[0,0]\#(more)}"#.utf8)))
	}
	func typed() -> [String] { link.frames.compactMap { ($0["input"] as? [[String: Any]])?.compactMap { $0["t"] as? String }.joined() } }
	screen.open(columns: 40, rows: 20)
	try picture()

	screen.disconnected()
	for text in ["l", "s"] { #expect(screen.send([.text(text)])) }
	screen.connected()
	#expect(screen.send([.text(" -a")]))
	try picture()
	try await until("what waited") { typed() == ["ls -a"] }

	var other = pane
	other.pid = 11
	screen.disconnected()
	#expect(screen.send([.text("rm")]))
	screen.reopen(other)
	try picture()
	#expect(screen.lost == 1)
	#expect(screen.send([.text("x")]))
	try await until("what is typed now") { typed() == ["ls -a", "x"] }

	screen.disconnected()
	#expect(screen.send([.text("rm")]))
	try picture(#","end":"closed""#)
	#expect(screen.lost == 2 && !screen.send([.text("rm")]))

	// A password typed as the prompt ran out: the shell it left behind never gets it.
	for (now, isSent) in [("Password: ", true), ("$ ", false)] {
		let asks = Screen(pane, in: remote, sizes: false)
		func shows(_ text: String) throws {
			let view = try #require(asks.view)
			asks.apply(try JSONDecoder().decode(ScreenStep.self, from: Data(#"{"v":"\#(view)","n":1,"size":[40,20],"lines":[0,0],"rows":[[0,["\#(text)"]]],"cursor":[0,\#(text.count),0,true]}"#.utf8)))
		}
		asks.open(columns: 40, rows: 20)
		try shows("Password: ")
		asks.disconnected()
		#expect(asks.send([.text("hunter2 \(now)"), .key("Enter")]))
		asks.connected()
		try shows(now)
		#expect(asks.lost == (isSent ? 0 : 1))
		asks.close()
	}
	try await until("the answer to what still asked") { typed().last == "hunter2 Password: " }

	let closed = Screen(pane, in: remote, sizes: false)
	closed.open(columns: 40, rows: 20)
	#expect(remote.typingLost == nil && closed.send([.text("make")]))
	closed.close()
	#expect(remote.typingLost?.pane == pane && !typed().contains("make"))
	await remote.forget()
}

/// On a line far away what is typed shows at once, with the cursor behind it, as soon as the program showed two
/// letters. After Enter, and once the connection is away, nothing does: it can be for a password.
@Test @MainActor func typedTextShowsBeforeTheComputerHasIt() async throws {
	let link = HandLink(first: [ready, #"{"t":"sessions","sessions":[]}"#])
	let remote = computer(link)
	await remote.start()
	try await until("the list") { remote.isCurrent }
	let pane = try JSONDecoder().decode(Terminal.Pane.self, from: Data(#"{"id":"s@1%1","pid":10,"tty":"/dev/pts/1","active":true}"#.utf8))
	let screen = Screen(pane, in: remote, sizes: false)
	// A machine with much to do stretches every wait, and with them the round trip the core learns from them.
	var now: UInt64 = 1_000
	screen.clock = { now }
	screen.open(columns: 40, rows: 2)
	var n = 0
	func shows(_ text: String, _ more: String = "") throws {
		n += 1
		let view = try #require(screen.view)
		screen.apply(try JSONDecoder().decode(ScreenStep.self, from: Data(#"{"v":"\#(view)","n":\#(n),"rows":[[0,["\#(text)"]]],"cursor":[0,\#(text.count),0,true],"lines":[0,5]\#(more)}"#.utf8)))
	}
	try shows("$ ", #","size":[40,2],"typed":0"#)
	for letter in ["g", "i"] { screen.send([.text(letter)]) }
	#expect(screen.ahead == nil && screen.shownCursor?.x == 2)
	now += 160
	try shows("$ g", #","typed":1"#)
	#expect(screen.ahead == nil && screen.shownCursor?.x == 3)
	try shows("$ gi", #","typed":2"#)
	screen.send([.text("x"), .key("BSpace"), .text("t")])
	screen.send([.text(" l")])
	#expect(screen.ahead == AheadText(line: 5, column: 4, text: "t l", cursor: 7) && screen.shownCursor?.x == 7)
	now += 160
	// A picture that is complete up to nothing new can hold some of it: nothing moves.
	try shows("$ git")
	#expect(screen.ahead == AheadText(line: 5, column: 4, text: "t l", cursor: 7) && screen.shownCursor?.x == 7)
	try shows("$ git", #","typed":3"#)
	#expect(screen.ahead == AheadText(line: 5, column: 5, text: " l", cursor: 7) && screen.shownCursor?.x == 7)
	now += 160
	try shows("$ git l", #","typed":4"#)
	#expect(screen.ahead == nil && screen.shownCursor?.x == 7)

	screen.send([.text("o"), .key("Enter"), .text("secret")])
	#expect(screen.ahead?.text == "o")
	// A question the program was not at before: what is typed for it does not show.
	try shows("Password: ")
	screen.send([.text("p")])
	#expect(screen.ahead == nil)
	now += 160
	try shows("Password: ", #","typed":6"#)
	screen.send([.text("q")])
	#expect(screen.ahead == nil)
	// Nor at a prompt that reads as one before, until letters show there anew: it can be for a password as well.
	try shows("$ ", #","typed":7"#)
	screen.send([.text("ls")])
	#expect(screen.ahead == nil)
	now += 160
	try shows("$ ls", #","typed":8"#)
	screen.send([.text("x")])
	#expect(screen.ahead?.text == "x")
	// Another screen of the program, where the cursor's line reads the same.
	let same = #","modes":{"alternate":true},"typed":9"#
	now += 160
	try shows("$ lsx", same)
	screen.send([.text("y")])
	#expect(screen.ahead == nil)
	now += 160
	try shows("$ lsxy", #","typed":10"#)
	screen.send([.text("z")])
	now += 160
	try shows("$ lsxyz", #","typed":11"#)
	screen.send([.text("!")])
	#expect(screen.ahead?.text == "!")
	// Its program ends before the letter is there: nothing of it stays.
	let ending = try #require(screen.view)
	screen.apply(try JSONDecoder().decode(ScreenStep.self, from: Data(#"{"v":"\#(ending)","n":99,"end":"closed","lost":true}"#.utf8)))
	#expect(screen.ahead == nil)
	screen.disconnected()
	screen.send([.text("secret")])
	#expect(screen.ahead == nil)

	await remote.forget()
}

/// What is typed while a terminal opens again goes only where the user saw the cursor: the same line in the same row, as
/// what stands beside it, or the next question in the same words, can ask for something else. And nothing of a program
/// shows, or is kept for the one that took its pane over.
@Test @MainActor func whatWaitsIsForTheSameQuestionOfTheSameProgram() async throws {
	let link = HandLink(first: [ready, #"{"t":"sessions","sessions":[]}"#])
	let remote = computer(link)
	await remote.start()
	try await until("the list") { remote.isCurrent }
	func pane(_ pid: Int) throws -> Terminal.Pane { try JSONDecoder().decode(Terminal.Pane.self, from: Data(#"{"id":"s@1%1","pid":\#(pid),"tty":"/dev/pts/1","active":true}"#.utf8)) }
	func show(_ text: String, _ beside: String = "", row: Int = 0, in screen: Screen) throws {
		let view = try #require(screen.view)
		screen.apply(try JSONDecoder().decode(ScreenStep.self, from: Data(#"{"v":"\#(view)","n":1,"size":[40,2],"rows":[[\#(row),["\#(text)\#(beside)"]]],"cursor":[\#(row),\#(text.count),0,true],"lines":[0,0],"typed":0}"#.utf8)))
	}
	for (beside, row, arrives) in [("", 0, true), ("  the name", 0, false), ("", 1, false)] {
		let screen = Screen(try pane(10), in: remote, sizes: false)
		screen.open(columns: 40, rows: 2)
		try show("Key: ", in: screen)
		screen.disconnected()
		screen.connected()
		let before = link.count(with: "input")
		#expect(screen.send([.text("secret")]))
		try show("Key: ", beside, row: row, in: screen)
		#expect(screen.lost == (arrives ? 0 : 1), "\(beside) \(row)")
		if arrives { try await until("what was typed") { link.count(with: "input") == before + 1 } }
		screen.close()
	}
	let screen = Screen(try pane(10), in: remote, sizes: false)
	screen.open(columns: 40, rows: 2)
	try show("Password: ", in: screen)
	screen.reopen(try pane(11))
	#expect(screen.shownText.isEmpty && !screen.send([.text("rm")]), "nobody asked for this yet")
	// Nor does it wait for the user's tmux keys first.
	let control = TerminalControl(remote: remote)
	#expect(!control.type(.key("C-b"), in: screen, act: { _, _ in }) && !control.type(.text("rm"), in: screen, act: { _, _ in }))
	try show("$ ", in: screen)
	#expect(screen.send([.text("ls")]))
	// The computer refuses to open it again: what it left loses its styles, and hidden text with them.
	screen.disconnected()
	screen.connected()
	screen.apply(try JSONDecoder().decode(ScreenStep.self, from: Data(#"{"v":"\#(try #require(screen.view))","n":1,"end":"changed"}"#.utf8)))
	#expect(screen.ended == "changed" && screen.shownText.isEmpty)
	await remote.forget()
}

/// A terminal gone back to shows how its program looked as it was left, only to look at: what is typed there goes once its
/// picture is here, if that still asks the same.
@Test @MainActor func aTerminalGoneBackToShowsHowItWasLeft() async throws {
	let link = HandLink(first: [ready, #"{"t":"sessions","sessions":[]}"#])
	let remote = computer(link)
	await remote.start()
	try await until("the list") { remote.isCurrent }
	func pane(_ number: Int, pid: Int) throws -> Terminal.Pane { try JSONDecoder().decode(Terminal.Pane.self, from: Data(#"{"id":"s@1%\#(number)","pid":\#(pid),"tty":"/dev/pts/1","active":true}"#.utf8)) }
	func open(_ number: Int, pid: Int = 10) throws -> Screen {
		let screen = Screen(try pane(number, pid: pid), in: remote, sizes: false)
		screen.open(columns: 40, rows: 2)
		return screen
	}
	func show(_ text: String, in screen: Screen) throws {
		screen.apply(try JSONDecoder().decode(ScreenStep.self, from: Data(#"{"v":"\#(try #require(screen.view))","n":1,"size":[40,2],"styles":{"1":{"f":2}},"rows":[[0,["\#(text)",1]]],"cursor":[0,\#(text.count),0,true],"lines":[0,0],"typed":0}"#.utf8)))
	}
	func seen(_ screen: Screen) -> String? { screen.before?.lines.first?.runs.map(\.text).joined() }
	for (now, arrives) in [("Key: ", true), ("$ ", false)] {
		let screen = try open(1)
		#expect(seen(screen) == (arrives ? nil : "Key: "))
		try show("Key: ", in: screen)
		#expect(screen.before == nil, "its own picture is here")
		screen.close()
		// Left again before anything came: what is known of it stays.
		try open(1).close()
		let again = try open(1)
		#expect(seen(again) == "Key: " && again.before?.styles[1] != nil)
		#expect(again.columns == 0 && again.shownText.isEmpty && !again.hasShown, "nothing of it is live")
		let before = link.count(with: "input")
		#expect(again.send([.text("secret")]) && again.ahead == nil)
		#expect(link.count(with: "input") == before, "it waits for the picture")
		try show(now, in: again)
		#expect(again.before == nil && again.lost == (arrives ? 0 : 1), "\(now)")
		if arrives { try await until("what was typed") { link.count(with: "input") == before + 1 } }
		again.close()
		if arrives { #expect(try seen(open(1)) == "Key: ") }
	}
	// Another program in the same pane, and one that ended, have no picture of it.
	#expect(try open(1, pid: 11).before == nil)
	let ending = try open(2)
	try show("bye", in: ending)
	ending.apply(try JSONDecoder().decode(ScreenStep.self, from: Data(#"{"v":"\#(try #require(ending.view))","n":2,"end":"gone"}"#.utf8)))
	ending.close()
	#expect(try open(2).before == nil)
	// As many as a person goes back and forth between, and none of a computer that was removed.
	for number in 10..<40 {
		let screen = try open(number)
		try show("\(number)", in: screen)
		screen.close()
	}
	#expect(try open(10).before == nil && seen(try open(39)) == "39")
	await remote.forget()
	#expect(try open(39).before == nil)
}

/// omp proposes words behind the cursor, and they change by themselves: letters typed at a terminal gone back to, or one
/// whose connection was away, go to it all the same, but no Enter, which would send what the user has not seen. In any
/// other program what stands there can be the question, and so it can in the shell that a suspended omp left the pane to.
@Test @MainActor func lettersGoBesideWhatOmpProposes() async throws {
	let session = #"{"pid":7,"name":"media","tty":"/dev/pts/7","project":"/w","status":"idle","since":1,"runningAgents":0,"controllable":true}"#
	let link = HandLink(first: [ready, #"{"t":"sessions","sessions":[\#(session)]}"#])
	let remote = computer(link)
	await remote.start()
	try await until("the list") { remote.isCurrent }
	for (tty, command, input, size, arrives) in [
		("/dev/pts/7", "omp", [ScreenInput.text("fix"), .text(" it")], 40, true), ("/dev/pts/7", "omp", [.text("fix"), .key("Enter")], 40, false),
		("/dev/pts/7", "omp", [.text("fix\n")], 40, false), ("/dev/pts/8", "gum", [.text("fix")], 40, false), ("/dev/pts/7", "omp", [.text("fix")], 30, false),
		("/dev/pts/7", nil, [.text("fix")], 40, false), ("/dev/pts/7", "python3", [.text("fix")], 40, false),
	] as [(String, String?, [ScreenInput], Int, Bool)] {
		let pane = try JSONDecoder().decode(Terminal.Pane.self, from: Data(#"{"id":"s@1%1","pid":10,"tty":"\#(tty)","active":true}"#.utf8))
		func show(_ behind: String, _ size: Int, in screen: Screen) throws {
			screen.apply(try JSONDecoder().decode(ScreenStep.self, from: Data(#"{"v":"\#(try #require(screen.view))","n":1,"size":[\#(size),2],"rows":[[0,["> \#(behind)"]]],"cursor":[0,2,0,true],"lines":[0,0],"typed":0}"#.utf8)))
		}
		remote.demo(terminals: [Terminal(id: "s@1", group: "work", index: 0, command: command, cwd: "/w", activeAt: 1, layout: "", panes: [pane])])
		let first = Screen(pane, in: remote, sizes: false)
		first.open(columns: 40, rows: 2)
		try show("ask anything", 40, in: first)
		first.close()
		let again = Screen(pane, in: remote, sizes: false)
		again.open(columns: 40, rows: 2)
		let before = link.count(with: "input")
		#expect(again.send(input))
		try show("run the tests", size, in: again)
		#expect(again.lost == (arrives ? 0 : 1), "\(tty) \(command ?? "the shell") \(input) \(size)")
		if arrives { try await until("the letters") { link.count(with: "input") == before + 1 } }
		again.close()
		// Where there is no room for all of it, none of it shows, and what is typed is for whatever is there.
		let small = Screen(pane, in: remote, sizes: false)
		small.open(columns: 20, rows: 2)
		#expect(small.before == nil)
		small.close()
		// Nor once the room shrinks, as by the phone's keyboard.
		let shrinks = Screen(pane, in: remote, sizes: false)
		shrinks.open(columns: 40, rows: 2)
		#expect(shrinks.before != nil || !arrives)
		shrinks.hasRoom(columns: 40, rows: 1)
		#expect(shrinks.before == nil)
		// What is typed until the program shows itself is for what stood there all the same.
		#expect(shrinks.send([.text("secret"), .key("Enter")]))
		let (sent, lost) = (link.count(with: "input"), shrinks.lost)
		try show("another question", 40, in: shrinks)
		if arrives { #expect(shrinks.lost == lost + 1 && link.count(with: "input") == sent) }
		shrinks.close()
		remote.pictures = []
	}
	await remote.forget()
}

/// What a program conceals is in the cells all the same, for copying: it is no letter the program shows, and what is typed
/// there never shows.
@Test @MainActor func whatAProgramConcealsNeverShows() async throws {
	let link = HandLink(first: [ready, #"{"t":"sessions","sessions":[]}"#])
	let remote = computer(link)
	await remote.start()
	try await until("the list") { remote.isCurrent }
	let pane = try JSONDecoder().decode(Terminal.Pane.self, from: Data(#"{"id":"s@1%1","pid":10,"tty":"/dev/pts/1","active":true}"#.utf8))
	for (style, shows) in [(0, true), (9, false)] {
		let screen = Screen(pane, in: remote, sizes: false)
		var now: UInt64 = 1_000
		screen.clock = { now }
		screen.open(columns: 40, rows: 2)
		let view = try #require(screen.view)
		func step(_ json: String) throws { screen.apply(try JSONDecoder().decode(ScreenStep.self, from: Data(#"{"v":"\#(view)",\#(json)}"#.utf8))) }
		try step(#""n":1,"size":[40,2],"styles":{"9":{"a":"h"}},"rows":[[0,["$ "]]],"cursor":[0,2,0,true],"lines":[0,0],"typed":0"#)
		for letter in ["a", "b"] { screen.send([.text(letter)]) }
		now += 160
		try step(#""n":2,"rows":[[0,["$ ",0,"ab",\#(style)]]],"cursor":[0,4,0,true],"typed":2"#)
		#expect(screen.cells(0).joined() == "$ ab")
		screen.send([.text("c")])
		#expect((screen.ahead?.text == "c") == shows)
		screen.close()
	}
	await remote.forget()
}

/// A view the computer let go since it heard no acknowledgement for a while is opened again by itself. It only looks
/// then: meanwhile another screen can have taken the window, which goes back to this one only when the user asks.
@Test @MainActor func aStalledViewIsOpenedAgain() async throws {
	let link = HandLink(first: [ready, #"{"t":"sessions","sessions":[]}"#])
	let remote = computer(link)
	await remote.start()
	try await until("the list") { remote.isCurrent }
	let pane = try JSONDecoder().decode(Terminal.Pane.self, from: Data(#"{"id":"s@1%1","pid":10,"tty":"/dev/pts/1","active":true}"#.utf8))
	let screen = Screen(pane, in: remote, sizes: true)
	screen.open(columns: 40, rows: 20)
	let first = try #require(screen.view)
	screen.apply(try JSONDecoder().decode(ScreenStep.self, from: Data(#"{"v":"\#(first)","n":1,"end":"stalled"}"#.utf8)))
	#expect(screen.ended == nil && screen.view != nil && screen.view != first && remote.screens[first] == nil)
	try await until("the new opening") { link.sent(op: "view").count == 2 }
	#expect(link.sent(op: "view").last?["sizes"] as? Bool == false && !screen.sizes)
	await remote.forget()
}

/// Each opening has its own styles and history: a new one draws the last picture until its own first one comes, and
/// then keeps nothing of the one before.
@Test @MainActor func aNewOpeningKeepsNothingOfTheOneBefore() async throws {
	let link = HandLink(first: [ready, #"{"t":"sessions","sessions":[]}"#])
	let remote = computer(link)
	await remote.start()
	try await until("the list") { remote.isCurrent }
	let pane = try JSONDecoder().decode(Terminal.Pane.self, from: Data(#"{"id":"s@1%1","pid":10,"tty":"/dev/pts/1","active":true}"#.utf8))
	let screen = Screen(pane, in: remote, sizes: false)
	screen.open(columns: 10, rows: 2)
	func step(_ json: String) throws {
		let view = try #require(screen.view)
		screen.apply(try JSONDecoder().decode(ScreenStep.self, from: Data(json.replacing("VIEW", with: view).utf8)))
	}
	try step(##"{"v":"VIEW","n":1,"size":[10,2],"styles":{"1":{"f":1}},"rows":[[0,["old",1]],[1,["two"]]],"lines":[0,0]}"##)
	try step(#"{"v":"VIEW","n":2,"scroll":1,"rows":[[1,["three"]]],"lines":[0,1]}"#)
	#expect(screen.history[0]?.text == "old" && screen.styles[1] != nil)

	screen.reopen()
	#expect(screen.lines[0].text == "two" && !screen.takesInput)
	try step(#"{"v":"VIEW","n":1,"size":[10,2],"rows":[[0,["new"]]],"lines":[4,4]}"#)
	#expect(screen.history.isEmpty && screen.styles == [0: .plain] && screen.lines[0].text == "new" && screen.takesInput)
	await remote.forget()
}
