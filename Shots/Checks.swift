import AppKit
import OmpKit
import SwiftUI

/// What the hand does in the real window, offscreen, with synthetic events: input reaches only the pane with the
/// keyboard, in the part the user is in. `OmoiShots <folder> checks` runs them, and fails when one does not hold.
@MainActor enum Checks {
	/// The number of checks that failed.
	static func all() -> Int {
		[keysStayInTheirPart(), aClickStaysHere(), aWayBackFromEverywhere(), aConversationOpensAtItsEnd(), dropsAndMoves(), closingUndoes(), oneComputerShows()].filter { !$0 }.count
	}

	/// After the keyboard goes from a terminal to an empty part beside it, the terminal is no longer the first responder,
	/// and the old view, should it still get a key or text, sends nothing.
	private static func keysStayInTheirPart() -> Bool {
		let (window, workspace, link) = make("@1")
		defer { window.close() }
		guard let screen = window.contentView?.firstDescendant(ScreenView.self) else { return fail("keys", "no terminal shows") }
		let terminalPart = workspace.focus
		// Keys go to the view directly: a key the window gave to a responder without a use for it would beep.
		guard window.firstResponder === screen else { return fail("keys", "the terminal is not the first responder") }
		// Enter, by its name: no input method stands between it and the view, which a window never key here has none of.
		screen.keyDown(with: enter(in: window))
		settle(window)
		let typed = inputs(link)
		guard typed > 0 else { return fail("keys", "a key in the terminal did not go out") }
		workspace.split(.across)
		settle(window)
		guard workspace.focus != terminalPart else { return fail("keys", "the keyboard did not move") }
		if window.firstResponder === screen { return fail("keys", "the terminal is still the first responder") }
		// The old view, should it still get a key or text.
		screen.keyDown(with: enter(in: window))
		screen.insertText("d", replacementRange: NSRange(location: NSNotFound, length: 0))
		settle(window)
		guard inputs(link) == typed else { return fail("keys", "input went on into the terminal: \(inputs(link) - typed) frames") }
		print("check keys: ok")
		return true
	}

	/// A click on the other pane gives it the keyboard here alone: nothing goes to tmux for it.
	private static func aClickStaysHere() -> Bool {
		let (window, _, link) = make("@2")
		defer { window.close() }
		let views = window.contentView?.descendants(ScreenView.self) ?? []
		guard views.count == 2, let other = views.first(where: { !$0.isActive }) else { return fail("click", "two panes do not show") }
		let before = link.sent.count
		let point = other.convert(CGPoint(x: other.bounds.midX, y: other.bounds.midY), to: nil)
		// What the window does with a click into a view that takes the keyboard, as a window that is never key here would.
		window.makeFirstResponder(other)
		for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
			guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
			if type == .leftMouseDown { other.mouseDown(with: event) } else { other.mouseUp(with: event) }
		}
		settle(window)
		guard other.isActive else { return fail("click", "the clicked pane did not take the keyboard") }
		let commands = link.sent.dropFirst(before).compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }.filter { $0["do"] as? String == "command" }
		guard commands.isEmpty else { return fail("click", "a click sent \(commands.count) tmux commands") }
		print("check click: ok")
		return true
	}

	/// Every sheet of the window leaves by Esc and by its own button; the model list goes back to Controls first; a part
	/// goes back to what it showed before, and forward again.
	private static func aWayBackFromEverywhere() -> Bool {
		let (window, workspace, _) = make("@1")
		defer { window.close() }
		guard let computer = lastComputer else { return fail("back", "no computer") }
		let id = computer.id
		var failed: [String] = []
		let session = computer.remote.session(11)
		// Esc is the key of each sheet's own Done or Cancel button: pressing it runs that very button. (SwiftUI's buttons
		// are drawn, not NSButtons, so an offscreen window has none to click.)
		let sheets: [(String, () -> AnyView)] = [
			("new session", { AnyView(NewSessionSheet(remote: computer.remote) { _ in }) }),
			("new terminal", { AnyView(NewTerminalSheet(computer: computer) { _ in }) }),
			("controls", { AnyView(ControlsSheet(remote: computer.remote, session: session)) }),
			("changes", { AnyView(ChangesSheet(session: session)) }),
			("to-dos", { AnyView(TodosSheet(session: session)) }),
			("usage", { AnyView(UsageSheet(computer: computer)) }),
			("pair", { AnyView(PairSheet(desk: Desk(computers: [computer]))) }),
		]
		// A sheet is a window of its own, which only shows on a screen: each is hosted by itself, as its window would.
		for (name, make) in sheets {
			var closed = false
			let sheet = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
			sheet.contentView = NSHostingView(rootView: make().environment(\.sheetClose, SheetClose { closed = true }))
			settle(sheet)
			_ = sheet.performKeyEquivalent(with: escape(in: sheet))
			settle(sheet)
			sheet.close()
			if !closed { failed.append("\(name) did not leave by Esc") }
		}
		// Adding a computer, as the start screen is opened again.
		var added = false
		let start = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 680, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
		start.contentView = NSHostingView(rootView: FirstStart(desk: Desk(computers: [computer])) { added = true })
		settle(start)
		_ = start.performKeyEquivalent(with: escape(in: start))
		settle(start)
		start.close()
		if !added { failed.append("add computer did not leave by Esc") }
		// The model list is a level inside Controls: Esc goes back there, and only then out.
		var closed = false
		let model = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
		model.contentView = NSHostingView(rootView: ControlsSheet(remote: computer.remote, session: session, picksModel: true).environment(\.sheetClose, SheetClose { closed = true }))
		settle(model)
		_ = model.performKeyEquivalent(with: escape(in: model))
		settle(model)
		if closed { failed.append("Esc in the model list left Controls too") }
		_ = model.performKeyEquivalent(with: escape(in: model))
		settle(model)
		if !closed { failed.append("Esc in Controls after the model list did not leave") }
		model.close()
		// Back and forward in a part.
		workspace.open(.session(computer: id, conversation: nil, pid: 11))
		workspace.open(.terminal(computer: id, id: "@2"))
		workspace.back()
		let back = workspace.focused?.item == .session(computer: id, conversation: nil, pid: 11)
		workspace.forward()
		let forward = workspace.focused?.item == .terminal(computer: id, id: "@2")
		if !back || !forward { failed.append("back \(back), forward \(forward)") }
		guard failed.isEmpty else { return fail("back", failed.joined(separator: "; ")) }
		print("check back: ok")
		return true
	}

	/// The computer the last window made: one per window here.
	private static var lastComputer: Computer?
	private static var lastDesk: Desk?

	/// A row dropped on each of the five places of a part, as the drop delegate places it; a part moved by its header to
	/// another part's edge; the usual layouts.
	private static func dropsAndMoves() -> Bool {
		let (window, workspace, _) = make("@1")
		defer { window.close() }
		guard let computer = lastComputer else { return fail("drop", "no computer") }
		var failed: [String] = []
		let row = Visit(item: .terminal(computer: computer.id, id: "@2"))
		for side in [Workspace.Side.left, .right, .up, .down] {
			// One part, which shows something else than the row.
			workspace.arrange(.one)
			workspace.open(.terminal(computer: computer.id, id: "@1"))
			let target = workspace.focus
			workspace.place(row, at: target, on: side)
			settle(window)
			let frames = workspace.layout.frames()
			guard workspace.parts.count == 2, let new = workspace.parts.first(where: { $0.item == row.item }), let old = frames[target], let placed = frames[new.id] else {
				failed.append("\(side): \(workspace.parts.count) parts")
				continue
			}
			let right = switch side {
			case .left: placed.maxX <= old.minX + 0.001
			case .right: placed.minX >= old.maxX - 0.001
			case .up: placed.maxY <= old.minY + 0.001
			case .down: placed.minY >= old.maxY - 0.001
			}
			if !right || workspace.focus != new.id { failed.append("\(side): not on that side, or without the keyboard") }
		}
		workspace.arrange(.one)
		workspace.place(row, at: workspace.focus, on: nil)
		if workspace.parts.count != 1 || workspace.focused?.item != row.item { failed.append("the middle did not replace") }
		// A part moves by its header to the left edge of another: the window still has two parts, in the other order.
		workspace.open(.terminal(computer: computer.id, id: "@1"))
		workspace.split(.across)
		workspace.open(.terminal(computer: computer.id, id: "@3"))
		let moving = workspace.focus
		let other = workspace.parts.first { $0.id != moving }!.id
		workspace.place(Visit(item: .terminal(computer: computer.id, id: "@3")), at: other, on: .left)
		workspace.remove(moving)
		settle(window)
		let order = workspace.parts.map { $0.item }
		if order != [.terminal(computer: computer.id, id: "@3"), .terminal(computer: computer.id, id: "@1")] { failed.append("the move gave \(order)") }
		for shape in Workspace.Shape.allCases {
			workspace.arrange(shape)
			if workspace.parts.count != shape.count { failed.append("\(shape.name) has \(workspace.parts.count) parts") }
		}
		settle(window)
		guard failed.isEmpty else { return fail("drop", failed.joined(separator: "; ")) }
		print("check drop: ok")
		return true
	}

	/// The sidebar shows the computer chosen, or all; the window keeps the choice over a restart.
	private static func oneComputerShows() -> Bool {
		let (window, workspace, _) = make("@1")
		defer { window.close() }
		guard let desk = lastDesk, let computer = lastComputer else { return fail("computer", "no desk") }
		let other = Computer(.ssh("buildbox"), remote: Remote(name: "buildbox", copy: "check-\(UUID().uuidString)", connection: Connection(watching: []) { throw LinkError.disconnected }))
		let two = Desk(computers: [computer, other])
		var failed: [String] = []
		workspace.shown = other.id
		if workspace.computers(in: two).map(\.id) != [other.id] { failed.append("the chosen one is not alone") }
		if !Lineup(workspace.computers(in: two)).terminals.isEmpty { failed.append("terminals of another computer are listed") }
		let kept = Workspace()
		if let data = try? JSONEncoder().encode(workspace.saved), let saved = try? JSONDecoder().decode(Workspace.Saved.self, from: data) { kept.restore(saved) }
		if kept.shown != other.id { failed.append("not kept over a restart") }
		workspace.shown = nil
		if workspace.computers(in: two).count != 2 { failed.append("All Computers does not show both") }
		_ = desk
		guard failed.isEmpty else { return fail("computer", failed.joined(separator: "; ")) }
		print("check computer: ok")
		return true
	}

	/// A terminal closed from the sidebar leaves it at once and comes back with Undo, and nothing goes to the computer;
	/// let run out, the close goes out with the panes it had.
	private static func closingUndoes() -> Bool {
		let (window, _, link) = make("@1")
		defer { window.close() }
		guard let desk = lastDesk, let computer = lastComputer else { return fail("close", "no desk") }
		Closing.seconds = (quiet: 0.6, busy: 1.0)
		defer { Closing.seconds = (quiet: 6, busy: 10) }
		let closes = { link.sent.compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }.count { $0["do"] as? String == "close" } }
		guard let entry = Lineup([computer]).terminals.first(where: { $0.name == "logs" }) else { return fail("close", "no terminal logs in the sidebar") }
		var failed: [String] = []
		desk.closing.close(entry, undo: nil)
		if Lineup([computer]).entry(for: entry.item) != nil { failed.append("still in the sidebar while closing") }
		if desk.closing.pending.first?.wasBusy != true { failed.append("journalctl runs in it, and it was not said") }
		desk.closing.undo(desk.closing.pending[0].id)
		settle(window)
		settle(window)
		if closes() != 0 { failed.append("Undo sent a close") }
		if Lineup([computer]).entry(for: entry.item) == nil { failed.append("not back after Undo") }
		desk.closing.close(entry, undo: nil)
		settle(window)
		settle(window)
		if closes() != 1 { failed.append("let run out, \(closes()) closes went out") }
		guard failed.isEmpty else { return fail("close", failed.joined(separator: "; ")) }
		print("check close: ok")
		return true
	}

	private static func escape(in window: NSWindow) -> NSEvent {
		NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
	}

	/// A long conversation with more before it opens at its end, and stays there when the todos show above the message
	/// field a moment later: neither is the reader scrolling away.
	private static func aConversationOpensAtItsEnd() -> Bool {
		let remote = Remote(name: "studio", copy: "check-\(UUID().uuidString)", connection: Connection(watching: []) { Scripted.link() })
		let said = (1...24).flatMap { number in
			["user", "assistant"].map { role in
				#"{"type":"message","id":"\#(role)\#(number)","timestamp":"2026-12-29T10:00:00Z","message":{"role":"\#(role)","content":[{"type":"text","text":"\#(String(repeating: "Message \(number) says something of some length. ", count: 14))"}]}}"#
			}
		}
		let status = #""title":"Fix the retry bug","model":{"provider":"anthropic","id":"o","name":"Opus 5.6"}"#
		remote.demo(11, entries: "[\(said.joined(separator: ","))]", status: "{\(status)}", reply: nil, tools: [:], hasMore: true)
		let computer = Computer(.here, remote: remote)
		Task { await remote.start() }
		let workspace = Workspace()
		workspace.open(.session(computer: computer.id, conversation: nil, pid: 11))
		let host = NSHostingView(rootView: DeskWindow(desk: Desk(computers: [computer]), workspace: workspace).tint(.accent))
		let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
		window.contentView = host
		defer { window.close() }
		settle(window)
		settle(window)
		guard let scroll = host.descendants(NSScrollView.self).max(by: { $0.frame.width < $1.frame.width }), let paper = scroll.documentView else { return fail("end", "no conversation shows") }
		var left: CGFloat { paper.frame.height - scroll.contentView.bounds.maxY }
		guard paper.frame.height > 2000 else { return fail("end", "the conversation is \(Int(paper.frame.height)) high, too short to tell") }
		guard left < 40 else { return fail("end", "it opened \(Int(left)) above its end") }
		remote.demo(11, status: #"{\#(status),"todos":[{"name":"Work","tasks":[{"content":"Find the fault","status":"in_progress"},{"content":"Fix it","status":"pending"}]}]}"#)
		settle(window)
		guard left < 40 else { return fail("end", "with the todos it is \(Int(left)) above its end") }
		print("check end: ok")
		return true
	}

	private static func make(_ terminal: String) -> (NSWindow, Workspace, ScriptedLink) {
		let link = Scripted.link()
		let remote = Remote(name: "studio", copy: "check-\(UUID().uuidString)", connection: Connection(watching: []) { link })
		let computer = Computer(.here, remote: remote)
		lastComputer = computer
		Task { await remote.start() }
		let workspace = Workspace()
		workspace.open(.terminal(computer: computer.id, id: terminal))
		let desk = Desk(computers: [computer])
		lastDesk = desk
		let host = NSHostingView(rootView: DeskWindow(desk: desk, workspace: workspace).tint(.accent))
		let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
		window.contentView = host
		settle(window)
		settle(window)
		return (window, workspace, link)
	}

	private static func settle(_ window: NSWindow) {
		for _ in 0..<4 {
			window.displayIfNeeded()
			RunLoop.main.run(until: .now + 0.25)
		}
	}

	private static func enter(in window: NSWindow) -> NSEvent {
		NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 0x24)!
	}

	/// Frames that carry input to a screen.
	private static func inputs(_ link: ScriptedLink) -> Int {
		link.sent.compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }.count { $0["input"] != nil }
	}

	private static func fail(_ check: String, _ why: String) -> Bool {
		print("check \(check): FAILED: \(why)")
		return false
	}
}

extension NSView {
	func descendants<View: NSView>(_: View.Type) -> [View] {
		subviews.flatMap { child in ((child as? View).map { [$0] } ?? []) + child.descendants(View.self) }
	}
}
