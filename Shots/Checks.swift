import AppKit
import OmpKit
import SwiftUI

/// What the hand does in the real window, offscreen, with synthetic events: input reaches only the pane with the
/// keyboard, in the part the user is in. `OmoiShots <folder> checks` runs them, and fails when one does not hold.
@MainActor enum Checks {
	/// The number of checks that failed.
	static func all() -> Int {
		[keysStayInTheirPart(), aClickStaysHere(), aConversationOpensAtItsEnd(), theReaderLeavesTheEnd(), theTextUnderTheEyeStays()].filter { !$0 }.count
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

	/// A long conversation with more before it opens at its end, and stays there when the todos show above the message
	/// field a moment later: neither is the reader scrolling away.
	private static func aConversationOpensAtItsEnd() -> Bool {
		let (window, remote, scroll, status) = longConversation()
		defer { window.close() }
		guard let paper = scroll?.documentView, let scroll else { return fail("end", "no conversation shows") }
		var left: CGFloat { paper.frame.height - scroll.contentView.bounds.maxY }
		guard paper.frame.height > 2000 else { return fail("end", "the conversation is \(Int(paper.frame.height)) high, too short to tell") }
		guard left < 40 else { return fail("end", "it opened \(Int(left)) above its end") }
		remote.demo(11, status: #"{\#(status),"todos":[{"name":"Work","tasks":[{"content":"Find the fault","status":"in_progress"},{"content":"Fix it","status":"pending"}]}]}"#)
		settle(window)
		guard left < 40 else { return fail("end", "with the todos it is \(Int(left)) above its end") }
		print("check end: ok")
		return true
	}

	/// The reader scrolls away from the end in the moment the todos show above the message field: they stay where they
	/// scrolled to, the room that changed does not take them back.
	private static func theReaderLeavesTheEnd() -> Bool {
		let (window, remote, scroll, status) = longConversation()
		defer { window.close() }
		guard let paper = scroll?.documentView, let scroll else { return fail("leave", "no conversation shows") }
		var left: CGFloat { paper.frame.height - scroll.contentView.bounds.maxY }
		guard left < 40 else { return fail("leave", "it opened \(Int(left)) above its end") }
		// A trackpad's scroll: it begins, goes on and ends; the todos come while it goes on.
		wheel(scroll, phase: 1, by: 240)
		remote.demo(11, status: #"{\#(status),"todos":[{"name":"Work","tasks":[{"content":"Find the fault","status":"in_progress"}]}]}"#)
		wheel(scroll, phase: 2, by: 240)
		settle(window)
		wheel(scroll, phase: 4, by: 0)
		settle(window)
		guard left > 300 else { return fail("leave", "the reader scrolled up, and it went back to \(Int(left)) above its end") }
		print("check leave: ok")
		return true
	}

	/// In the middle of a long conversation, a page that comes in above leaves the text under the eye where it is; a
	/// narrower window leaves the row under the eye where it begins.
	private static func theTextUnderTheEyeStays() -> Bool {
		let (window, remote, scroll, _) = longConversation()
		defer { window.close() }
		guard let scroll, let paper = scroll.documentView else { return fail("still", "no conversation shows") }
		scroll.contentView.scroll(to: NSPoint(x: 0, y: paper.frame.height / 2))
		scroll.reflectScrolledClipView(scroll.contentView)
		settle(window)
		guard let (key, top) = underTheEye(in: window, scroll) else { return fail("still", "no text in sight") }
		let earlier = (1...10).flatMap { number in
			["user", "assistant"].map { role in
				#"{"type":"message","id":"early-\#(role)\#(number)","timestamp":"2026-12-29T09:00:00Z","message":{"role":"\#(role)","content":[{"type":"text","text":"Earlier \#(number), long enough to take a few lines of its own in the column."}]}}"#
			}
		}
		remote.demo(11, earlier: "[\(earlier.joined(separator: ","))]", hasMore: false)
		settle(window)
		guard let moved = place(of: key, in: window).map({ $0 - top }), abs(moved) < 2 else {
			return fail("still", "a page above moved the text under the eye by \(place(of: key, in: window).map { Int($0 - top) } ?? 9999) points")
		}
		guard let (row, rowTop) = underTheEye(in: window, scroll, firstOfRow: true) else { return fail("still", "no row in sight") }
		window.setContentSize(NSSize(width: 980, height: 800))
		settle(window)
		guard let after = place(of: row, in: window), abs(after - rowTop) < 2 else {
			return fail("still", "a narrower window moved the row under the eye by \(place(of: row, in: window).map { Int($0 - rowTop) } ?? 9999) points")
		}
		print("check still: ok")
		return true
	}

	/// The text nearest the top of the sight, and where its top is in the window; with `firstOfRow`, the first text of
	/// the row there, which begins where the row begins.
	private static func underTheEye(in window: NSWindow, _ scroll: NSScrollView, firstOfRow: Bool = false) -> (PieceKey, CGFloat)? {
		let sight = scroll.convert(scroll.contentView.frame, to: nil)
		let shown = (window.contentView?.descendants(PieceView.self) ?? []).map { ($0.key, $0.convert($0.bounds, to: nil).maxY) }.filter { $0.1 <= sight.maxY && $0.1 > sight.minY }
		guard let nearest = shown.max(by: { $0.1 < $1.1 }) else { return nil }
		guard firstOfRow else { return nearest }
		return shown.filter { $0.0.row == nearest.0.row }.max { $0.1 < $1.1 }
	}

	private static func place(of key: PieceKey, in window: NSWindow) -> CGFloat? {
		window.contentView?.descendants(PieceView.self).first { $0.key == key && $0.window != nil }.map { $0.convert($0.bounds, to: nil).maxY }
	}

	/// A scroll of the trackpad, in one of its phases (began 1, changed 2, ended 4).
	private static func wheel(_ scroll: NSScrollView, phase: Int64, by points: Int32) {
		guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: points, wheel2: 0, wheel3: 0) else { return }
		event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
		event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
		if let scrolled = NSEvent(cgEvent: event) { scroll.scrollWheel(with: scrolled) }
		RunLoop.main.run(until: .now + 0.05)
	}

	/// A long conversation with more before it, open in a window: its scroll view, and its status without todos.
	private static func longConversation() -> (NSWindow, Remote, NSScrollView?, String) {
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
		settle(window)
		settle(window)
		return (window, remote, host.descendants(NSScrollView.self).max { $0.frame.width < $1.frame.width }, status)
	}

	private static func make(_ terminal: String) -> (NSWindow, Workspace, ScriptedLink) {
		let link = Scripted.link()
		let remote = Remote(name: "studio", copy: "check-\(UUID().uuidString)", connection: Connection(watching: []) { link })
		let computer = Computer(.here, remote: remote)
		Task { await remote.start() }
		let workspace = Workspace()
		workspace.open(.terminal(computer: computer.id, id: terminal))
		let host = NSHostingView(rootView: DeskWindow(desk: Desk(computers: [computer]), workspace: workspace).tint(.accent))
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
