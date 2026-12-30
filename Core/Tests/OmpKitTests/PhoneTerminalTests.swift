import Foundation
import Testing

@testable import OmpKit

/// A window of the test computer: `panes` by their numbers, the first one active.
private func window(_ index: Int, panes: [Int], cwd: String = "/home/a/shop") -> String {
	let list = panes.enumerated().map { #"{"id":"%\#($1)","pid":\#(100 + $1),"tty":"/dev/pts/\#($1)","active":\#($0 == 0)}"# }
	return #"{"id":"@\#(index)","server":"s","group":"0","index":\#(index),"cwd":"\#(cwd)","activeAt":\#(index),"layout":"a,80x24,0,0,1","panes":[\#(list.joined(separator: ","))]}"#
}

private let studio = #"{"t":"ready","name":"studio","v":1,"features":["terminals"],"home":"/home/a"}"#

/// A computer with these windows, which answers every request with an empty result, a start with window 9.
@MainActor private func computer(_ windows: [String]) async throws -> (Remote, HandLink) {
	let link = HandLink(first: [studio, #"{"t":"sessions","sessions":[]}"#, #"{"t":"terminals","terminals":[\#(windows.joined(separator: ","))]}"#]) { data in
		guard let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let id = frame["id"] as? String else { return [] }
		let data = frame["do"] as? String == "start" ? #"{"terminal":\#(window(9, panes: [9], cwd: frame["cwd"] as? String ?? ""))}"# : "{}"
		return [#"{"t":"result","id":"\#(id)","data":\#(data)}"#]
	}
	let remote = computer(link)
	await remote.start()
	try await until("the terminals") { remote.terminals.count == windows.count }
	return (remote, link)
}

/// The frames sent to the views, in their order, with their names.
private func views(_ link: HandLink) -> [[String: Any]] { link.frames.filter { $0["v"] != nil } }

/// The screen's first step: its size and one line.
@MainActor private func step(_ screen: Screen, n: Int = 1, columns: Int = 100, line: String = "$ ", sizes: Bool? = nil, pane: String? = nil) throws -> String {
	let view = try #require(screen.view)
	let more = (sizes.map { #","sizes":\#($0)"# } ?? "") + (pane.map { #","pane":\#($0)"# } ?? "")
	return #"{"v":"\#(view)","n":\#(n),"size":[\#(columns),30],"rows":[[0,["\#(line)"]]],"cursor":[0,2,0,true]\#(more)}"#
}

/// A window that was there already is looked at as it is, until "Fit to this iPhone"; leaving, the background and
/// coming back give the size back and look again.
@Test @MainActor func aWindowThatWasThereIsLookedAt() async throws {
	let (remote, link) = try await computer([window(1, panes: [1])])
	let phone = PhoneTerminal(remote: remote, terminalID: "@1", startedHere: false)
	phone.appear()
	let screen = try #require(phone.screen)
	#expect(!screen.sizes && screen.follows && phone.condition(fitting: 40) == .opening)
	screen.open(columns: 40, rows: 20)
	try await until("the opening") { views(link).contains { $0["op"] as? String == "view" } }
	#expect(views(link).first { $0["op"] as? String == "view" }?["sizes"] as? Bool == false)
	link.give([try step(screen)])
	try await until("the first step") { screen.hasShown }
	// Wider than the phone: it says so, and offers the phone's size.
	#expect(phone.condition(fitting: 40) == .atOtherSize && phone.condition(fitting: 120) == nil)
	phone.fit()
	try await until("the size taken") { views(link).contains { $0["sizes"] as? Bool == true } }
	#expect(screen.sizes)

	phone.background()
	try await until("the size given back") { views(link).contains { $0["close"] as? Bool == true } }
	phone.active()
	try await until("open again") { views(link).count { $0["op"] as? String == "view" } == 2 }
	#expect(views(link).last { $0["op"] as? String == "view" }?["sizes"] as? Bool == false && !screen.sizes)
	phone.leave()
	try await until("closed on leaving") { views(link).count { $0["close"] as? Bool == true } == 2 }
	#expect(!phone.isOnScreen)
	await remote.forget()
}

/// One started on the phone has the phone's size from the start; it starts in the folder asked for, or the home one.
@Test @MainActor func aTerminalStartedHereHasThePhonesSize() async throws {
	let (remote, link) = try await computer([window(1, panes: [1], cwd: "/home/a/docs")])
	#expect(remote.recentFolders == ["/home/a", "/home/a/docs"] && remote.expanded("~/shop") == "/home/a/shop" && remote.expanded("/etc") == "/etc")
	let started = try await remote.startTerminal(in: nil)
	#expect(link.frames.last { $0["do"] as? String == "start" }?["cwd"] as? String == "/home/a" && started.id == "@9")
	_ = try await remote.startTerminal(in: remote.expanded("~/shop"))
	#expect(link.frames.last { $0["do"] as? String == "start" }?["cwd"] as? String == "/home/a/shop")

	let phone = PhoneTerminal(remote: remote, terminalID: "@1", startedHere: true)
	phone.appear()
	#expect(phone.screen?.sizes == true)
	await remote.forget()
}

/// One pane fills the screen; the next and the one before go around the window, and a pane that ends leaves the
/// screen on the one tmux made active, which shows from then on.
@Test @MainActor func severalPanesOneAtATime() async throws {
	let (remote, link) = try await computer([window(2, panes: [2, 3, 4])])
	let phone = PhoneTerminal(remote: remote, terminalID: "@2", startedHere: false)
	phone.appear()
	#expect(phone.pane?.id == "%2")
	let first = try #require(phone.screen)
	first.open(columns: 40, rows: 20)
	phone.step(1)
	#expect(phone.pane?.id == "%3" && phone.screen !== first && first.view == nil)
	phone.step(-1)
	phone.step(-1)
	#expect(phone.pane?.id == "%4")
	phone.act(.pane(.next), open: { _ in Issue.record("no window opens") }, own: { _ in Issue.record("nothing of the app's") })
	#expect(phone.pane?.id == "%2")
	phone.act(.pane(.last), open: { _ in }, own: { _ in })
	#expect(phone.pane?.id == "%4")

	// The screen goes on with %3 when %4 ends: that one shows from then on.
	let screen = try #require(phone.screen)
	screen.open(columns: 40, rows: 20)
	link.give([try step(screen, pane: #"{"id":"%3","pid":103}"#)])
	try await until("the next pane") { screen.pane.id == "%3" }
	#expect(!phone.show() && phone.pane?.id == "%3" && phone.screen === screen)
	await remote.forget()
}

/// Ctrl and Alt of the key row stay for one key, a second tap holds them; a paste neither takes them nor changes.
/// What cannot be sent says why.
@Test @MainActor func typingWithTheKeyRow() async throws {
	let (remote, link) = try await computer([window(1, panes: [1])])
	let phone = PhoneTerminal(remote: remote, terminalID: "@1", startedHere: false)
	phone.appear()
	let screen = try #require(phone.screen)
	phone.type(.text("x"), open: { _ in }, own: { _ in })
	#expect(phone.keys.notice == "Not sent: the terminal is not open yet.")

	screen.open(columns: 40, rows: 20)
	link.give([try step(screen)])
	try await until("the first step") { screen.takesInput }
	// This computer has no keys to tell: what is typed goes as it is.
	await phone.loadKeys()
	phone.latch.control = .once
	phone.type(.text("c"), open: { _ in }, own: { _ in })
	#expect(phone.latch.control == .off)
	phone.latch.alt = phone.latch.alt.next.next
	phone.paste("two words", open: { _ in }, own: { _ in })
	phone.type(.key("Left"), open: { _ in }, own: { _ in })
	phone.type(.text("f"), open: { _ in }, own: { _ in })
	#expect(phone.latch.alt == .held)
	try await until("what was typed") { link.frames.count { $0["input"] != nil } == 4 }
	let typed = link.frames.compactMap { $0["input"] as? [[String: Any]] }.flatMap(\.self)
	#expect(typed.map { $0["k"] as? String ?? $0["p"] as? String ?? "" } == ["C-c", "two words", "M-Left", "M-f"])
	await remote.forget()
}

/// A web address in what a program wrote opens from where it is touched, without the marks around it.
@Test @MainActor func aLinkIsFoundWhereItIsTouched() async throws {
	let (remote, link) = try await computer([window(1, panes: [1])])
	let screen = Screen(try #require(remote.terminals.first?.panes.first), in: remote, sizes: false)
	screen.open(columns: 60, rows: 20)
	link.give([try step(screen, line: "see (https://example.com/a_(b)?q=1). ok")])
	try await until("the line") { screen.hasShown }
	let line = screen.top
	#expect(screen.link(at: .init(line: line, column: 10))?.absoluteString == "https://example.com/a_(b)?q=1")
	#expect(screen.link(at: .init(line: line, column: 2)) == nil && screen.link(at: .init(line: line, column: 37)) == nil)
	await remote.forget()
}

@Test @MainActor func theLatchGoesOnceHeldOff() {
	let latch = KeyLatch()
	#expect(latch.apply(to: .text("a")) == .text("a"))
	latch.control = latch.control.next
	#expect(latch.apply(to: .text(" ")) == .key("C-Space") && latch.control == .off)
	latch.control = latch.control.next.next
	#expect(latch.apply(to: .text("A")) == .key("C-a") && latch.apply(to: .key("Up")) == .key("C-Up") && latch.control == .held)
	#expect(latch.apply(to: .paste("x")) == .paste("x") && latch.control == .held)
	latch.control = latch.control.next
	#expect(latch.control == .off)
}
