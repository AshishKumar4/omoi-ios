import AppKit
import OmpKit
import SwiftUI
import UniformTypeIdentifiers

/// What the hand does in the real window, offscreen, with synthetic events: input reaches only the pane with the
/// keyboard, in the part the user is in. `OmoiShots <folder> checks` runs them, and fails when one does not hold.
@MainActor enum Checks {
	/// The number of checks that failed.
	static func all() -> Int {
		[keysStayInTheirPart(), aClickStaysHere(), aTerminalShownAgainWakes(), everyPaneShows(), textShowsOnItsGround(), aTerminalLeftShowsAtOnce(), aWayBackFromEverywhere(), aConversationOpensAtItsEnd(), theReaderLeavesTheEnd(), aSlowHandIsNotPulledBack(), earlierPagesComeInAbove(), theTextUnderTheEyeStays(), theEndIsFollowed(), theLastLineShows(), dropsAndMoves(), closingUndoes(), closingIsExact(), oneThingShows(), whatIsDrawnEnds(), oneComputerShows(), swipeOnlyWhereSeen(), aTimeSitsAsText(), theSameWordsWaitApart(), aLateChangeComesBackOnce(), theLiveEndHolds(), whoIsAtTheEndIsLive(), noRowIsDrawnOverAnother(), whatOpensMakesRoom(), aDragSelectsWhatItCovers(), aDropOnTheFieldIsAPicture(), switchingShowsItAsLeft(), theLightChanges(), everyOneIsListed(), anAnswerIsToldOnce(), aFileLinkOpensBeside(), picturesShow(), linksOfAReplyOpen(), formulasAreDrawnAndCopiedAsWritten()].filter { !$0 }.count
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

	/// Each pane of a window shows what its program wrote, whichever was added last, before and after the keyboard moves
	/// from one to the other.
	private static func everyPaneShows() -> Bool {
		for moves in [false, true] {
			let (window, _, _) = make("@2")
			defer { window.close() }
			settle(window)
			guard let content = window.contentView else { return fail("panes", "no window") }
			let panes = content.descendants(ScreenView.self)
			guard panes.count == 2 else { return fail("panes", "\(panes.count) panes of two") }
			if moves, let other = panes.first(where: { !$0.isActive }) {
				window.makeFirstResponder(other)
				settle(window)
			}
			let places = panes.map { ($0.screen?.pane.id ?? "", $0.convert($0.bounds, to: content).intersection(content.bounds)) }
			guard let picture = composited(content, scale: 1) else { return fail("panes", "no picture") }
			for (id, place) in places {
				let top = content.isFlipped ? place.minY : content.bounds.height - place.maxY
				func color(_ x: CGFloat, _ y: CGFloat) -> NSColor? { picture.colorAt(x: Int(x), y: Int(y))?.usingColorSpace(.deviceRGB) }
				guard place.width > 100, place.height > 100, let ground = color(place.maxX - 6, top + place.height - 6) else { return fail("panes", "\(id) has no place: \(place)") }
				var drawn = 0
				for y in stride(from: top + 2, to: top + place.height - 2, by: 1) {
					for x in stride(from: place.minX + 2, to: place.maxX - 2, by: 1) {
						guard let dot = color(x, y) else { continue }
						if abs(dot.redComponent - ground.redComponent) + abs(dot.greenComponent - ground.greenComponent) + abs(dot.blueComponent - ground.blueComponent) > 0.4 { drawn += 1 }
					}
				}
				guard drawn > 300 else { return fail("panes", "\(id) shows \(drawn) dots\(moves ? ", after the keyboard went to the other one" : "")") }
			}
		}
		print("check panes: ok")
		return true
	}

	/// The head of a list of processes, black on green as its program writes it, can be read in light and dark.
	private static func textShowsOnItsGround() -> Bool {
		for appearance in [NSAppearance.Name.aqua, .darkAqua] {
			let (window, _, _) = make("@2")
			defer { window.close() }
			window.appearance = NSAppearance(named: appearance)
			settle(window)
			settle(window)
			guard let content = window.contentView, let pane = content.descendants(ScreenView.self).first(where: { $0.screen?.lines.first?.runs.contains { $0.text.contains("COMMAND") } ?? false }) else { return fail("ground", "no list of processes") }
			guard let picture = composited(content, scale: 2) else { return fail("ground", "no picture") }
			let place = pane.convert(pane.bounds, to: content)
			let top = content.isFlipped ? place.minY : content.bounds.height - place.maxY
			func brightness(_ x: CGFloat, _ y: CGFloat) -> CGFloat? {
				guard let dot = picture.colorAt(x: Int(x * 2), y: Int(y * 2))?.usingColorSpace(.sRGB) else { return nil }
				let parts = [dot.redComponent, dot.greenComponent, dot.blueComponent].map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
				return 0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2]
			}
			// Left of the first word, whose line begins with a space.
			guard let ground = brightness(place.minX + 3, top + 8) else { return fail("ground", "no ground") }
			var most: CGFloat = 1
			for y in stride(from: top + 3, to: top + 16, by: 0.5) {
				for x in stride(from: place.minX + 8, to: place.minX + 200, by: 0.5) {
					guard let dot = brightness(x, y) else { continue }
					most = max(most, (max(dot, ground) + 0.05) / (min(dot, ground) + 0.05))
				}
			}
			guard most > 4 else { return fail("ground", "\(appearance == .aqua ? "light" : "dark"): text shows \(most) to 1 on its ground") }
		}
		print("check ground: ok")
		return true
	}

	/// Back in a terminal, its last picture shows before the computer answered, and its own once it did.
	private static func aTerminalLeftShowsAtOnce() -> Bool {
		let (window, workspace, link) = make("@1")
		defer { window.close() }
		guard let computer = lastComputer, let content = window.contentView else { return fail("left", "no window") }
		func show(_ id: String) {
			workspace.open(.terminal(computer: computer.id, id: id))
			settle(window)
			settle(window)
		}
		/// How strongly the strongest text of the terminal shows, and in how many dots.
		func look() -> (dots: Int, most: CGFloat)? {
			guard let pane = content.firstDescendant(ScreenView.self), let picture = composited(content, scale: 1) else { return nil }
			let place = pane.convert(pane.bounds, to: content).intersection(content.bounds)
			let top = content.isFlipped ? place.minY : content.bounds.height - place.maxY
			func color(_ x: CGFloat, _ y: CGFloat) -> NSColor? { picture.colorAt(x: Int(x), y: Int(y))?.usingColorSpace(.deviceRGB) }
			guard let ground = color(place.maxX - 6, top + place.height - 6) else { return nil }
			var (dots, most): (Int, CGFloat) = (0, 0)
			// Below the line that says it is opening.
			for y in stride(from: top + 60, to: top + place.height - 2, by: 1) {
				for x in stride(from: place.minX + 2, to: place.maxX - 2, by: 1) {
					guard let dot = color(x, y) else { continue }
					let away = abs(dot.redComponent - ground.redComponent) + abs(dot.greenComponent - ground.greenComponent) + abs(dot.blueComponent - ground.blueComponent)
					if away > 0.2 { dots += 1 }
					most = max(most, away)
				}
			}
			return (dots, most)
		}
		show("@2")
		link.hold("view")
		show("@1")
		guard let waiting = look(), waiting.dots > 300 else { return fail("left", "nothing shows before the computer answered: \(look().map { "\($0.dots) dots" } ?? "no terminal")") }
		link.letGo()
		settle(window)
		settle(window)
		guard let live = look(), live.dots > 300, live.most > waiting.most * 1.5 else { return fail("left", "its own picture does not stand out: \(waiting) before, \(look().map { "\($0)" } ?? "none") after") }
		print("check left: ok")
		return true
	}

	/// A terminal shown again at launch is only looked at until the user goes into it: then it takes their keys, by a
	/// click on it as well as by another terminal opened in its place.
	private static func aTerminalShownAgainWakes() -> Bool {
		for way in ["a click", "a new terminal"] {
			let (window, workspace, link) = make("@1")
			defer { window.close() }
			guard let computer = lastComputer else { return fail("wakes", "no computer") }
			workspace.restore(workspace.saved)
			settle(window)
			guard let asleep = window.contentView?.firstDescendant(ScreenView.self), !asleep.takesInput else { return fail("wakes", "a terminal shown again takes keys before the user went into it") }
			if way == "a click" {
				let point = asleep.convert(CGPoint(x: asleep.bounds.midX, y: asleep.bounds.midY), to: nil)
				guard let event = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return fail("wakes", "no click") }
				asleep.mouseDown(with: event)
			} else {
				workspace.open(.terminal(computer: computer.id, id: "@2"), in: workspace.focus, replacing: .terminal(computer: computer.id, id: "@1"))
			}
			settle(window)
			settle(window)
			guard let screen = window.contentView?.descendants(ScreenView.self).first(where: \.isActive), screen.takesInput else { return fail("wakes", "after \(way) the terminal takes no keys") }
			let before = inputs(link)
			screen.keyDown(with: enter(in: window))
			settle(window)
			guard inputs(link) > before else { return fail("wakes", "after \(way) a key did not go out") }
		}
		print("check wakes: ok")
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
			("controls", { AnyView(ControlsSheet(remote: computer.remote, session: session) { _ in }) }),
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
		model.contentView = NSHostingView(rootView: ControlsSheet(remote: computer.remote, session: session, picksModel: true) { _ in }.environment(\.sheetClose, SheetClose { closed = true }))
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
		workspace.sidebarComputer = other.id
		if workspace.computers(in: two).map(\.id) != [other.id] { failed.append("the chosen one is not alone") }
		if !Lineup(workspace.computers(in: two)).terminals.isEmpty { failed.append("terminals of another computer are listed") }
		let kept = Workspace()
		if let data = try? JSONEncoder().encode(workspace.saved), let saved = try? JSONDecoder().decode(Workspace.Saved.self, from: data) { kept.restore(saved) }
		if kept.sidebarComputer != other.id { failed.append("not kept over a restart") }
		workspace.sidebarComputer = nil
		if workspace.computers(in: two).count != 2 { failed.append("All Computers does not show both") }
		_ = desk
		guard failed.isEmpty else { return fail("computer", failed.joined(separator: "; ")) }
		print("check computer: ok")
		return true
	}

	/// Every session and terminal of a computer stands in the sidebar exactly once, drawn, in the section the shared core
	/// lists it in; a window a session runs in is that session. For the made-up computer of the pictures, and for one over
	/// the wire whose sessions ask, fail, work, rest, are unread and are supervised; also after one of them is resumed in
	/// another process, and after one ends.
	private static func everyOneIsListed() -> Bool {
		var failed: [String] = []
		/// What the sidebar of `desk` shows of its one computer, against what that computer has.
		func compare(_ what: String, _ desk: Desk, _ workspace: Workspace, _ window: NSWindow) {
			settle(window)
			guard let computer = desk.computers.first else { return failed.append("\(what): no computer") }
			let remote = computer.remote
			let lineup = Lineup(workspace.computers(in: desk))
			let sections: [(OmoiCore.Section, [Lineup.Entry])] = [(.asks, lineup.needsYou), (.replied, lineup.replied), (.working, lineup.working), (.ready, lineup.ready), (.terminals, lineup.terminals)]
			let shown = sections.flatMap { section, entries in entries.map { (section: section, item: $0.item) } }
			let ttys = Set(remote.sessions.compactMap(\.tty))
			var had: [(name: String, item: Item, section: OmoiCore.Section?)] = remote.sessions.map { session in
				("session \(session.pid)", .session(computer: computer.id, conversation: session.sessionId, pid: session.pid), remote.listed.first { $0.pid == Int64(session.pid) }?.section)
			}
			had += remote.terminals.filter { !$0.panes.contains { ttys.contains($0.tty) } }.map { ("window \($0.id)", .terminal(computer: computer.id, id: $0.id), .terminals) }
			if remote.sessions.isEmpty { failed.append("\(what): the computer has no sessions") }
			for (name, item, section) in had {
				let places = shown.filter { $0.item == item }
				if places.count != 1 {
					failed.append("\(what): \(name) stands \(places.count) times")
				} else if places[0].section != section {
					failed.append("\(what): \(name) under \(places[0].section), the core lists it \(section.map { "under \($0)" } ?? "nowhere")")
				}
				if workspace.rows[item] == nil { failed.append("\(what): \(name) is not drawn") }
			}
			if shown.count != had.count { failed.append("\(what): \(shown.count) rows for \(had.count) sessions and windows") }
		}
		func open(_ computer: Computer) -> (Desk, Workspace, NSWindow) {
			let (desk, workspace) = (Desk(computers: [computer]), Workspace())
			let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1200, height: 1000), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
			window.contentView = NSHostingView(rootView: DeskWindow(desk: desk, workspace: workspace).tint(.accent))
			return (desk, workspace, window)
		}

		let (madeUp, madeUpWorkspace, madeUpWindow) = open(Computer(.here, remote: Demo.remote("home")))
		compare("made up", madeUp, madeUpWorkspace, madeUpWindow)
		madeUpWindow.close()

		let link = Scripted.link(conversations: true)
		let remote = Remote(name: "studio", copy: "check-\(UUID().uuidString)", connection: Connection(watching: []) { link })
		Task { await remote.start() }
		let (desk, workspace, window) = open(Computer(.here, remote: remote))
		defer { window.close() }
		settle(window)
		let now = Date.now.timeIntervalSince1970 * 1000
		/// A session as the computer lists it; by default its conversation and terminal are its own.
		func session(_ pid: Int, of conversation: String? = nil, in tty: Int? = nil, _ status: String, _ more: String = "", since minutes: Double) -> String {
			#"{"pid":\#(pid),"sessionId":"\#(conversation ?? "s\(pid)")","name":"part\#(pid)","tty":"/dev/pts/\#(tty ?? pid)","project":"/home/a/shop","status":"\#(status)","since":\#(now - minutes * 60_000),"runningAgents":0,"controllable":true\#(more)}"#
		}
		let sessions = [
			session(11, "working", #","doing":"bash","line":"bun test payments""#, since: 2),
			session(12, "asking", #","asks":"Which account pays?""#, since: 5),
			session(13, "idle", #","problem":"The sign-in expired.""#, since: 9),
			session(14, "idle", #","line":"Done long ago.""#, since: 300),
			session(15, "idle", #","line":"Done just now.""#, since: 1),
			session(16, "idle", #","supervisedBy":"s11","line":"Renamed the module.""#, since: 20),
		]
		link.push(#"{"t":"sessions","sessions":[\#(sessions.joined(separator: ","))]}"#)
		settle(window)
		// The owner read one long ago; the one done just now is unread.
		remote.look(at: 14)
		compare("over the wire", desk, workspace, window)
		// 11 goes on in another process, in the same window (@3); then 12 ends.
		link.push(#"{"t":"sessions","changed":[\#(session(21, of: "s11", in: 11, "working", #","line":"bun test payments""#, since: 0.1))],"gone":[11]}"#)
		compare("resumed elsewhere", desk, workspace, window)
		link.push(#"{"t":"sessions","gone":[12]}"#)
		compare("one ended", desk, workspace, window)
		if remote.sessions.map(\.pid).sorted() != [13, 14, 15, 16, 21] { failed.append("the computer has \(remote.sessions.map(\.pid).sorted())") }
		guard failed.isEmpty else { return fail("listed", failed.joined(separator: "; ")) }
		print("check listed: ok")
		return true
	}

	/// An answer stands behind the questions until it is read: the window in front tells it once, not one of the session
	/// that shows there; opening the session reads it and tells the computer so, and what the computer still lists of it
	/// stays read. Nobody at the Mac, nothing is read. Going through the list with the keys reads nothing.
	private static func anAnswerIsToldOnce() -> Bool {
		var failed: [String] = []
		let isHere = Owner.isHere
		defer { Owner.isHere = isHere }
		Owner.isHere = { true }
		let link = Scripted.link(conversations: true)
		let remote = Remote(name: "studio", copy: "check-\(UUID().uuidString)", connection: Connection(watching: []) { link })
		let computer = Computer(.here, remote: remote)
		Task { await remote.start() }
		let (desk, workspace) = (Desk(computers: [computer]), Workspace())
		workspace.open(.session(computer: computer.id, conversation: "s11", pid: 11))
		let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
		window.contentView = NSHostingView(rootView: DeskWindow(desk: desk, workspace: workspace).tint(.accent).environment(\.controlActiveState, .key))
		defer { window.close() }
		settle(window)
		settle(window)
		let start = Date.now.timeIntervalSince1970 * 1000
		func list(_ pid: Int, _ status: String, answered seconds: Double?) {
			let reply = seconds.map { #","reply":{"at":\#(start + $0 * 1000),"text":"**Done.** Two files changed."}"# } ?? ""
			link.push(#"{"t":"sessions","changed":[{"pid":\#(pid),"sessionId":"s\#(pid)","name":"part\#(pid)","project":"/home/a/shop","status":"\#(status)","since":\#(start),"runningAgents":0,"controllable":true\#(reply)}]}"#)
			settle(window)
		}
		/// The answer itself, as a session tells it.
		func write(_ pid: Int, answered seconds: Double) {
			let at = Date(timeIntervalSince1970: start / 1000 + seconds).formatted(.iso8601)
			link.push(#"{"s":\#(pid),"f":{"type":"entry","entry":{"type":"message","id":"answer\#(seconds)","timestamp":"\#(at)","message":{"role":"assistant","stopReason":"stop","content":[{"type":"text","text":"**Done.** Two files changed."}]}}}}"#)
		}
		func told() -> [String] {
			link.sent.compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }.filter { $0["op"] as? String == "seen" }.map { "\($0["sessionId"] ?? "")+\(Int((($0["at"] as? Double) ?? 0) - start) / 1000)" }
		}
		func replied() -> [Int] { Lineup([computer]).replied.compactMap { if case .session(let session) = $0.kind { session.pid } else { nil } } }

		// The one that shows answers: the list can tell of it before a slow line has brought it. It is read once it shows.
		list(11, "idle", answered: 100)
		if !told().isEmpty { failed.append("read before it showed: \(told())") }
		write(11, answered: 101)
		settle(window)
		settle(window)
		if told() != ["s11+100"] || !replied().isEmpty { failed.append("the one that shows: told \(told()), listed \(replied())") }
		// Another one does, while it works on: listed first, and told.
		write(12, answered: 201)
		list(12, "working", answered: 200)
		if replied() != [12] || Lineup([computer]).all.first?.item != .session(computer: computer.id, conversation: "s12", pid: 12) { failed.append("the other one is not first: \(replied())") }
		if !remote.news.isEmpty { failed.append("the window did not tell it") }
		if told().count != 1 { failed.append("read without being opened: \(told())") }
		picture(window, "replied")
		// The keys go over it: it shows in passing.
		workspace.preview = .session(computer: computer.id, conversation: "s12", pid: 12)
		settle(window)
		if told().count != 1 { failed.append("read in passing: \(told())") }
		workspace.preview = nil
		// Opened while nobody is there, then someone comes.
		Owner.isHere = { false }
		workspace.open(.session(computer: computer.id, conversation: "s12", pid: 12))
		settle(window)
		if told().count != 1 { failed.append("read with nobody there: \(told())") }
		Owner.isHere = { true }
		settle(window)
		settle(window)
		if told() != ["s11+100", "s12+200"] || !replied().isEmpty { failed.append("opened: told \(told()), listed \(replied())") }
		// The computer has not heard yet.
		list(12, "idle", answered: 200)
		if !replied().isEmpty { failed.append("read, and listed again") }
		// The next answer of the one that shows no more.
		list(11, "idle", answered: 300)
		if replied() != [11] { failed.append("the next answer is not listed") }
		// Read on another device.
		list(11, "idle", answered: nil)
		if !replied().isEmpty { failed.append("read elsewhere, and still listed") }
		guard failed.isEmpty else { return fail("replied", failed.joined(separator: "; ")) }
		print("check replied: ok")
		return true
	}

	/// An end goes only to exactly what was closed: a terminal whose pane runs another process by then, and a process that
	/// shows another conversation by then, are left running and the bar says so; a session without its conversation is
	/// not ended from here. Each close has its own Undo, and a second close of the same is refused. A quit undoes at once.
	private static func closingIsExact() -> Bool {
		let (window, _, link) = make("@1")
		defer { window.close() }
		guard let desk = lastDesk, let computer = lastComputer else { return fail("exact", "no desk") }
		Closing.seconds = (quiet: 0.6, busy: 0.6)
		defer { Closing.seconds = (quiet: 6, busy: 10) }
		let sent = { (op: String, what: String?) in
			link.sent.compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }.count { $0["op"] as? String == op && (what == nil || $0["do"] as? String == what) }
		}
		var failed: [String] = []
		let closing = desk.closing

		// The terminal's pane runs another process when the time is over.
		guard let logs = Lineup([computer]).terminals.first(where: { $0.name == "logs" }), case .terminal(let terminal) = logs.kind else { return fail("exact", "no terminal logs") }
		closing.close(logs, undo: nil)
		var respawned = terminal
		respawned.panes[0].pid = 999
		if let json = try? JSONEncoder().encode(respawned), let text = String(data: json, encoding: .utf8) {
			link.push(#"{"t":"terminals","changed":[\#(text)]}"#)
		}
		settle(window)
		settle(window)
		if sent("terminal", "close") != 0 { failed.append("a respawned pane was closed") }
		if closing.problem != "logs has changed meanwhile and was left running." { failed.append("the bar said \(closing.problem ?? "nothing")") }
		closing.problem = nil

		// A session begins in the shell of a window before the time is over: it is not ended with it.
		guard let build = Lineup([computer]).terminals.first(where: { $0.name == "build" }) else { return fail("exact", "no terminal build") }
		closing.close(build, undo: nil)
		link.push(#"{"t":"sessions","changed":[{"pid":150,"sessionId":"N","tty":"/dev/pts/2","project":"/home/a/shop","status":"idle","since":1,"runningAgents":0,"controllable":true}]}"#)
		settle(window)
		settle(window)
		if sent("terminal", "close") != 0 { failed.append("a session that began in the window was ended with it") }
		closing.problem = nil

		// Conversation A moves from process 100 to 200, and 100 shows B by then.
		let row = { (pid: Int, id: String) in #"{"pid":\#(pid),"sessionId":"\#(id)","name":"s\#(pid)","project":"/home/a/shop","status":"idle","since":1,"runningAgents":0,"controllable":true}"# }
		link.push(#"{"t":"sessions","sessions":[\#(row(100, "A"))]}"#)
		settle(window)
		guard let a = Lineup([computer]).ready.first(where: { $0.item == .session(computer: computer.id, conversation: "A", pid: 100) }) else { return fail("exact", "no session A") }
		closing.close(a, undo: nil)
		link.push(#"{"t":"sessions","sessions":[\#(row(100, "B")),\#(row(200, "A"))]}"#)
		settle(window)
		settle(window)
		if sent("end", nil) != 0 { failed.append("an end went out to a process that shows another conversation") }
		if case .session(let session)? = Lineup([computer]).entry(for: .session(computer: computer.id, conversation: "A", pid: 100))?.kind, session.pid != 200 {
			failed.append("conversation A was found in process \(session.pid)")
		}
		closing.problem = nil

		// Without a conversation it is not ended from here.
		link.push(#"{"t":"sessions","sessions":[{"pid":300,"name":"new","project":"/home/a","status":"idle","since":1,"runningAgents":0,"controllable":true}]}"#)
		settle(window)
		if let fresh = Lineup([computer]).ready.first(where: { if case .session(let s) = $0.kind { s.pid == 300 } else { false } }) {
			closing.close(fresh, undo: nil)
			if !closing.pending.isEmpty { failed.append("a session without a conversation was closed") }
		} else { failed.append("no session 300") }
		closing.problem = nil

		// Two closes, the second undone by its button: ⌘Z then undoes the first, not nothing. A second close of the same
		// is refused.
		Closing.seconds = (quiet: 30, busy: 30)
		link.push(#"{"t":"sessions","sessions":[\#(row(400, "C")),\#(row(500, "D"))]}"#)
		settle(window)
		let undo = UndoManager()
		undo.groupsByEvent = false
		let entries = Lineup([computer]).ready
		guard let c = entries.first(where: { $0.name == "s400" }), let d = entries.first(where: { $0.name == "s500" }) else { return fail("exact", "no sessions C and D") }
		for entry in [c, d] {
			undo.beginUndoGrouping()
			closing.close(entry, undo: undo)
			undo.endUndoGrouping()
		}
		closing.close(c, undo: undo)
		if closing.pending.count != 2 { failed.append("a second close of the same was taken: \(closing.pending.count) pending") }
		if let second = closing.pending.last { closing.undo(second.id) }
		undo.undo()
		if !closing.pending.isEmpty { failed.append("⌘Z did not undo the first close: \(closing.pending.map(\.name))") }

		// A quit undoes what is pending at once.
		closing.close(c, undo: nil)
		closing.cancelAll()
		if !closing.pending.isEmpty || !computer.hidden.isEmpty { failed.append("a quit left a close pending") }
		settle(window)
		if sent("end", nil) != 0 { failed.append("\(sent("end", nil)) ends went out") }
		guard failed.isEmpty else { return fail("exact", failed.joined(separator: "; ")) }
		print("check exact: ok")
		return true
	}

	/// What a part shows is one thing for all: with terminal A open and B only looked at through the sidebar's keys, the
	/// title and File > Close are B's. A part dragged away whose place shows something else by the drop stays; one that
	/// still shows it leaves. A close sent and not answered yet refuses a second one.
	private static func oneThingShows() -> Bool {
		let (window, workspace, link) = make("@1")
		defer { window.close() }
		guard let desk = lastDesk, let computer = lastComputer else { return fail("shows", "no desk") }
		Closing.seconds = (quiet: 30, busy: 30)
		defer { Closing.seconds = (quiet: 6, busy: 10) }
		var failed: [String] = []
		let a = Item.terminal(computer: computer.id, id: "@1")
		guard let b = Lineup([computer]).terminals.first(where: { $0.item != a }) else { return fail("shows", "no second terminal") }

		workspace.preview = b.item
		settle(window)
		let focus = Focus(desk: desk, workspace: workspace)
		if focus.item != b.item || focus.title != b.name { failed.append("the menus show \(focus.title) while the part shows \(b.name)") }
		if let drawn = focus.drawn { desk.closing.close(drawn, on: computer, undo: nil) }
		if desk.closing.pending.map(\.item) != [b.item] { failed.append("File > Close closed \(desk.closing.pending.map(\.name)) in place of \(b.name)") }
		desk.closing.cancelAll()
		workspace.preview = nil
		settle(window)

		// The source shows another terminal by the drop: it stays where it is.
		workspace.split(.across)
		guard let source = workspace.parts.first(where: { $0.item == a }), let target = workspace.parts.first(where: { $0.id != source.id }) else { return fail("shows", "no two parts") }
		let dragged = source.visit
		workspace.open(b.item, in: source.id, replacing: a)
		workspace.move(dragged, from: (workspace, source.id), to: target.id, on: nil)
		if !workspace.parts.contains(where: { $0.id == source.id && $0.item == b.item }) { failed.append("a part that showed another by the drop left") }
		if !workspace.parts.contains(where: { $0.id == target.id && $0.item == a }) { failed.append("the drop did not show it") }
		// It still shows it: it leaves.
		let again = workspace.parts.first { $0.id == source.id }?.visit ?? dragged
		workspace.move(again, from: (workspace, source.id), to: target.id, on: .right)
		if workspace.parts.contains(where: { $0.id == source.id }) { failed.append("a moved part stayed in its place") }
		settle(window)

		// Sent and not answered: a second close is refused.
		Closing.seconds = (quiet: 0.3, busy: 0.3)
		link.hold("terminal")
		guard let logs = Lineup([computer]).terminals.first(where: { $0.item == a }) else { return fail("shows", "no terminal logs") }
		desk.closing.close(logs, undo: nil)
		settle(window)
		settle(window)
		desk.closing.close(logs, undo: nil)
		if !desk.closing.pending.isEmpty { failed.append("a second close went in before the computer answered the first") }
		link.letGo()
		settle(window)
		guard failed.isEmpty else { return fail("shows", failed.joined(separator: "; ")) }
		print("check shows: ok")
		return true
	}

	/// What is ended is what is drawn: File > Close takes the identity from the screens and the `Session` on screen, and
	/// the list is only asked whether exactly that still lives. A pane run again while the old one is still drawn is left
	/// running; a conversation that moved to another process is ended there, never the one that took its old number; and
	/// that number is no longer taken for the moved conversation.
	private static func whatIsDrawnEnds() -> Bool {
		let (window, workspace, link) = make("@1")
		defer { window.close() }
		guard let desk = lastDesk, let computer = lastComputer else { return fail("drawn", "no desk") }
		Closing.seconds = (quiet: 30, busy: 30)
		defer { Closing.seconds = (quiet: 6, busy: 10) }
		var failed: [String] = []
		let remote = computer.remote
		let focus = { Focus(desk: desk, workspace: workspace) }

		// The list names a new process in the pane, while the screen still draws the old one.
		guard case .terminal(let id, let panes)? = focus().drawn, id == "@1", panes.map(\.pid) == [101] else { return fail("drawn", "the terminal draws \(String(describing: focus().drawn))") }
		guard var respawned = remote.terminals.first(where: { $0.id == "@1" }) else { return fail("drawn", "no terminal @1") }
		respawned.panes[0].pid = 999
		if let json = try? JSONEncoder().encode(respawned), let text = String(data: json, encoding: .utf8) { link.push(#"{"t":"terminals","changed":[\#(text)]}"#) }
		settle(window)
		if case .terminal(_, let panes)? = focus().drawn, panes.map(\.pid) != [101] { failed.append("the terminal is said to draw \(panes.map(\.pid))") }
		if let drawn = focus().drawn { desk.closing.close(drawn, on: computer, undo: nil) }
		if !desk.closing.pending.isEmpty || desk.closing.problem != "It has changed meanwhile and was left running." {
			failed.append("a replaced pane was closed: \(desk.closing.pending.map(\.name)), \(desk.closing.problem ?? "nothing said")")
		}
		desk.closing.problem = nil

		// The pane ends: no close target. Opened again for the new process, it has none either until the first picture of
		// that opening came, since until then the old lines show.
		let view = link.sent.compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }.last { $0["op"] as? String == "view" && ($0["pane"] as? [String: Any])?["id"] as? String == "%1" }?["v"] as? String
		guard let view else { return fail("drawn", "no view of %1") }
		link.hold("view")
		link.push(#"{"v":"\#(view)","n":2,"end":"exited"}"#)
		settle(window)
		if focus().drawn != nil { failed.append("an ended pane is a close target") }
		settle(window)
		let reopened = link.sent.compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }.contains { $0["op"] as? String == "view" && $0["v"] as? String != view && ($0["pane"] as? [String: Any])?["pid"] as? Int == 999 }
		if !reopened { failed.append("the ended pane was not opened again for its new process") }
		if focus().drawn != nil { failed.append("a pane opened again is a close target before its first picture") }
		link.letGo()
		settle(window)
		if focus().drawn != .terminal(id: "@1", panes: [respawned.panes[0].named]) { failed.append("after its first picture the terminal draws \(String(describing: focus().drawn))") }

		// Conversation A in process 100 moves to 200, and 100 is used again by B.
		let row = { (pid: Int, id: String) in #"{"pid":\#(pid),"sessionId":"\#(id)","name":"s\#(pid)","project":"/home/a/shop","status":"idle","since":1,"runningAgents":0,"controllable":true}"# }
		link.push(#"{"t":"sessions","sessions":[\#(row(100, "A"))]}"#)
		settle(window)
		workspace.open(.session(computer: computer.id, conversation: "A", pid: 100))
		settle(window)
		if focus().drawn != .session(pid: 100, sessionId: "A") { failed.append("the conversation draws \(String(describing: focus().drawn))") }
		let a = remote.session(100)
		link.push(#"{"t":"sessions","sessions":[\#(row(200, "A"))]}"#)
		settle(window)
		link.push(#"{"t":"sessions","sessions":[\#(row(100, "B")),\#(row(200, "A"))]}"#)
		settle(window)
		if a.pid != 200 { failed.append("A did not go on in its new process") }
		if remote.session(100) === a { failed.append("number 100 still leads to A while B runs there") }
		if focus().drawn != .session(pid: 200, sessionId: "A") { failed.append("the part draws \(String(describing: focus().drawn)) for A") }
		if let drawn = focus().drawn { desk.closing.close(drawn, on: computer, undo: nil) }
		if desk.closing.pending.map(\.what) != [.session(pid: 200, sessionId: "A")] { failed.append("File > End Session closed \(desk.closing.pending.map(\.what))") }
		desk.closing.cancelAll()
		settle(window)

		// Two parts change places, each with a conversation the other showed before: each tells what it draws itself.
		link.push(#"{"t":"sessions","sessions":[\#(row(100, "B")),\#(row(200, "A")),\#(row(300, "C"))]}"#)
		workspace.split(.across)
		settle(window)
		let (left, right) = (workspace.parts[0].id, workspace.parts[1].id)
		for (part, pid, id) in [(left, 100, "B"), (left, 300, "C"), (right, 200, "A"), (right, 100, "B"), (left, 200, "A")] {
			workspace.enter(part)
			workspace.open(.session(computer: computer.id, conversation: id, pid: pid))
			settle(window)
		}
		workspace.enter(right)
		workspace.arrange(.two)
		settle(window)
		if workspace.parts.map(\.id) != [right, left] { failed.append("the parts did not change places") }
		for (part, what) in [(right, Closing.What.session(pid: 100, sessionId: "B")), (left, .session(pid: 200, sessionId: "A"))] {
			let drawn = workspace.drawn[part]?.session?.what
			if drawn != what { failed.append("the \(part == right ? "right" : "left") part, moved, is said to draw \(String(describing: drawn)), not \(what)") }
		}
		guard failed.isEmpty else { return fail("drawn", failed.joined(separator: "; ")) }
		print("check drawn: ok")
		return true
	}

	/// A swipe closes only a row the owner sees: with 40 rows and the list scrolled, no row is taken just under the list's
	/// foot or above it, a row in sight is taken where it shows, and none while the palette is open. The points are the
	/// window's, decided as a swipe's are.
	private static func swipeOnlyWhereSeen() -> Bool {
		let (window, workspace, link) = make("@1")
		defer { window.close() }
		let rows = (1...40).map { #"{"pid":\#(1000 + $0),"sessionId":"s\#($0)","name":"row \#($0)","project":"/home/a/shop","status":"idle","since":\#($0),"runningAgents":0,"controllable":true}"# }
		link.push(#"{"t":"sessions","sessions":[\#(rows.joined(separator: ","))]}"#)
		settle(window)
		guard let host = window.contentView, let list = host.descendants(NSScrollView.self).filter({ $0.convert($0.bounds, to: host).minX < 20 }).max(by: { $0.frame.height < $1.frame.height }) else { return fail("swipe", "no sidebar list") }
		let clip = list.contentView
		clip.scroll(to: NSPoint(x: 0, y: 700))
		list.reflectScrolledClipView(clip)
		settle(window)
		var failed: [String] = []
		// As the window decides, at points of the window: just below the list (its foot) and just above it (its head).
		let edges = list.convert(list.bounds, to: nil)
		for point in [NSPoint(x: edges.midX, y: edges.minY - 12), NSPoint(x: edges.midX, y: edges.maxY + 12)] {
			if let row = swipedRow(at: point, in: window, workspace: workspace) { failed.append("a swipe at \(Int(point.y)), outside the list \(Int(edges.minY))–\(Int(edges.maxY)), takes \(row)") }
		}
		// A row in sight, where it shows; none while the palette is open.
		let inside = { (rect: CGRect) in host.convert(host.isFlipped ? CGPoint(x: rect.midX, y: rect.midY) : CGPoint(x: rect.midX, y: host.bounds.height - rect.midY), to: nil) }
		if let seen = workspace.rows.first(where: { $0.value.height > 20 && edges.contains(inside($0.value)) }) {
			if swipedRow(at: inside(seen.value), in: window, workspace: workspace) != seen.key { failed.append("a row in sight is not taken") }
			workspace.isFinding = true
			if swipedRow(at: inside(seen.value), in: window, workspace: workspace) != nil { failed.append("a row under the palette is taken") }
			workspace.isFinding = false
		} else {
			failed.append("no row in sight")
		}
		guard failed.isEmpty else { return fail("swipe", failed.joined(separator: "; ")) }
		print("check swipe: ok")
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
		// The reader's own scroll up, by the keys, as wheel and trackpad end in the same place; the todos come in the same
		// moment.
		scroll.scrollPageUp(nil)
		remote.demo(11, status: #"{\#(status),"todos":[{"name":"Work","tasks":[{"content":"Find the fault","status":"in_progress"}]}]}"#)
		settle(window)
		guard left > 300 else { return fail("leave", "the reader scrolled up, and it went back to \(Int(left)) above its end") }
		print("check leave: ok")
		return true
	}

	/// The reader's hand moves the list, as a trackpad, the scroller and a selection dragged over the edge tell it.
	private static func pull(_ scroll: NSScrollView, by distance: CGFloat) {
		let clip = scroll.contentView
		clip.scroll(to: NSPoint(x: clip.bounds.minX, y: max(-scroll.contentInsets.top, clip.bounds.minY + distance)))
		scroll.reflectScrolledClipView(clip)
		NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
	}

	/// A slow hand takes the list up from the end while a reply grows under it: nothing pulls it back. Let go still near
	/// the end, it goes there again and "Live" never shows; taken further, the reader stays where they are.
	private static func aSlowHandIsNotPulledBack() -> Bool {
		let (window, remote, scroll, _) = longConversation()
		defer { window.close() }
		guard let list = scroll as? TranscriptView, let paper = list.documentView else { return fail("hand", "no conversation shows") }
		let clip = list.contentView
		var said = ""
		var failed: [String] = []
		func slowly(_ steps: Int) {
			NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: list)
			let from = clip.bounds.minY
			for step in 1...steps {
				pull(list, by: -3)
				said += "word\(step) and a few more of them to fill a line.\n\n"
				remote.demo(11, reply: [(.text, said)])
				window.displayIfNeeded()
				RunLoop.main.run(until: .now + 0.02)
				let off = clip.bounds.minY - (from - CGFloat(step) * 3)
				if abs(off) > 1.5 { return failed.append("step \(step) of \(steps), 3 points each, was moved by \(Int(off))") }
			}
		}
		func letGo() {
			NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: list)
			settle(window)
		}
		slowly(8)
		if !list.followsEnd { failed.append("24 points up already left the end") }
		letGo()
		let left = paper.frame.height - clip.bounds.maxY
		if !list.followsEnd || left > 12 { failed.append("let go 24 points up, it stayed \(Int(left)) above its end") }
		slowly(20)
		if list.followsEnd { failed.append("60 points up still followed the end") }
		let read = clip.bounds.minY
		letGo()
		if abs(clip.bounds.minY - read) > 1.5 { failed.append("let go 60 points up, it moved by \(Int(clip.bounds.minY - read))") }
		guard failed.isEmpty else { return fail("hand", failed.joined(separator: "; ")) }
		print("check hand: ok")
		return true
	}

	/// At the very top, where an earlier page comes in, the reader stays at the message they read: the page is above them,
	/// to be scrolled to, and the conversation does not run on to its beginning by itself. So again and again, until none
	/// is left.
	private static func earlierPagesComeInAbove() -> Bool {
		let entries = (1...150).flatMap { number in
			["user", "assistant"].map { role in
				#"{"type":"message","id":"\#(role)\#(number)","timestamp":"2026-12-29T10:00:00Z","message":{"role":"\#(role)","content":[{"type":"text","text":"\#(String(repeating: "Message \(number) of the \(role) says something. ", count: 14))"}]}}"#
			}
		}
		let (window, session, _) = NumberedHub(changes: true, entries: entries, isWorking: false, shown: 20).opened(width: 1000, height: 700)
		defer { window.close() }
		settle(window)
		guard let list = window.contentView?.descendants(TranscriptView.self).filter { !$0.isHiddenOrHasHiddenAncestor }.first else { return fail("earlier", "no conversation shows") }
		var failed: [String] = []
		list.scrollPageUp(nil)
		var rounds = 0
		while session.hasMore, rounds < 40 {
			rounds += 1
			// To the top in one pull, before the next page can come.
			pull(list, by: -100_000)
			window.displayIfNeeded()
			guard let (row, offset) = list.readerRow else { return fail("earlier", "nothing shows at the top") }
			let had = session.entries.count
			for _ in 0..<40 {
				RunLoop.main.run(until: .now + 0.02)
				window.displayIfNeeded()
			}
			let now = list.offset(of: row)
			if now.map({ abs($0 - offset) > 1.5 }) ?? true { failed.append("round \(rounds): what was read moved from \(Int(offset)) to \(now.map { String(Int($0)) } ?? "nowhere")") }
			if session.hasMore, list.contentView.bounds.minY < 3 * list.contentView.bounds.height { failed.append("round \(rounds): only \(Int(list.contentView.bounds.minY)) points are above") }
			if session.entries.count - had > 160 { failed.append("round \(rounds): it ran on by \(session.entries.count - had) messages by itself") }
		}
		if session.hasMore { failed.append("its beginning never came") }
		guard failed.isEmpty else { return fail("earlier", failed.prefix(3).joined(separator: "; ")) }
		print("check earlier: ok, \(rounds) times at the top")
		return true
	}

	/// Who reads the end follows it while a reply grows in many small steps, two of them in one frame now and then, while
	/// its tail goes away and while the message field grows; only the reader's own scroll up leaves it, and their scroll
	/// down to the end follows it again.
	private static func theEndIsFollowed() -> Bool {
		let (window, remote, scroll, _) = longConversation()
		defer { window.close() }
		guard let scroll, let paper = scroll.documentView else { return fail("follow", "no conversation shows") }
		var left: CGFloat { paper.frame.height - scroll.contentView.bounds.maxY }
		var said = ""
		func grow(_ words: Int) {
			for word in 0..<words {
				said += word % 8 == 7 ? "word\(word).\n\n" : "word\(word) "
				remote.demo(11, reply: [(.text, said)])
				// Every other word comes in the same frame as the next.
				if word % 2 == 1 {
					window.displayIfNeeded()
					RunLoop.main.run(until: .now + 0.02)
				}
			}
			settle(window)
		}
		grow(40)
		guard left < 40 else { return fail("follow", "a reply that grew word by word left it \(Int(left)) above its end") }
		remote.demo(11, reply: nil)
		settle(window)
		guard left < 40 else { return fail("follow", "a tail that went away left it \(Int(left)) above its end") }
		Drafts.shared[Drafts.key(computer: Place.here.id, session: remote.session(11))].text = "One\ntwo\nthree\nfour\nfive"
		settle(window)
		guard left < 40 else { return fail("follow", "a message field that grew left it \(Int(left)) above its end") }
		scroll.scrollPageUp(nil)
		settle(window)
		guard left > 200 else { return fail("follow", "the reader scrolled up and is \(Int(left)) above its end") }
		let sight = scroll.contentView.bounds.minY
		grow(20)
		guard abs(scroll.contentView.bounds.minY - sight) < 2 else { return fail("follow", "the reader scrolled up, and growth moved them by \(Int(scroll.contentView.bounds.minY - sight)) points") }
		scroll.scrollToEndOfDocument(nil)
		settle(window)
		grow(20)
		guard left < 40 else { return fail("follow", "back at the end by the reader's scroll, growth was not followed: \(Int(left)) above") }
		print("check follow: ok")
		return true
	}

	/// In the middle of a long conversation, a page that comes in above leaves the text under the eye where it is; a
	/// narrower window leaves the row under the eye where it begins.
	private static func theTextUnderTheEyeStays() -> Bool {
		let (window, remote, scroll, _) = longConversation()
		defer { window.close() }
		guard let scroll, let paper = scroll.documentView else { return fail("still", "no conversation shows") }
		// Up into the middle as a reader goes there: only the reader's own scroll stops following the end.
		for _ in 0..<6 { scroll.scrollPageUp(nil) }
		settle(window)
		guard paper.frame.height - scroll.contentView.bounds.maxY > 1000 else { return fail("still", "six pages up left the sight \(Int(paper.frame.height - scroll.contentView.bounds.maxY)) above the end") }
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
		// A narrower window rewraps the text, and lines move within their rows; what stays is the row the reader sees begin,
		// where it begins in the sight. Known: its text can sit lower in it afterwards, 20 points on the runner.
		guard let list = scroll as? TranscriptView, let (row, offset) = list.readerRow else { return fail("still", "no row in sight") }
		window.setContentSize(NSSize(width: 980, height: 800))
		settle(window)
		guard let after = list.offset(of: row), abs(after - offset) <= 1 else {
			return fail("still", "a narrower window moved the row the reader sees begin (\(row)) from \(Int(offset)) to \(list.offset(of: row).map { String(Int($0)) } ?? "out of sight") points below the top of the sight")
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

	/// A long conversation with more before it, open in a window: its scroll view, and its status without todos.
	/// What the owner sees, not a flag: after every step of a growing reply its last line is inside the visible rect. The
	/// reply has gone on for hours, and grows in small steps, two of them now and then within one frame, with a table and
	/// code that take their height after layout; the status of seven working agents comes twice a second; the to-dos come
	/// halfway; the thinking folds at step 20. Then one real scroll up leaves the end, and more does not move the reader.
	private static func theLastLineShows() -> Bool {
		let (window, remote, scroll, status) = longConversation()
		defer { window.close() }
		guard let scroll, let paper = scroll.documentView else { return fail("last line", "no conversation shows") }
		var left: CGFloat { paper.frame.height - scroll.contentView.bounds.maxY }
		var text = ""
		let agents = (1...7).map { #"{"id":"Agent\#($0)","name":"task","status":"running","task":"Part \#($0)","doing":"bash"}"# }.joined(separator: ",")
		func grow(_ step: Int) {
			text += step % 6 == 0
				? "| file | before | after |\n|---|---|---|\n| resize.test.ts | \(step) s | 0.4 s |\n\n```swift\nlet pool = try await sharedPool()\n```\n\n"
				: "Line \(step) of a reply that grows while it is read.\n\n"
			let thinking = String(repeating: "It weighs the pool against a fresh one per test. ", count: 12)
			remote.demo(11, reply: Demo.hours + (step < 20 ? [(.thinking, thinking), (.text, text)] : [(.text, text)]))
		}
		func working(todos: Bool) {
			let list = todos ? #","todos":[{"name":"Work","tasks":[{"content":"Find the fault","status":"in_progress"},{"content":"Fix it","status":"pending"}]}]"# : ""
			remote.demo(11, status: #"{\#(status),"working":true,"agents":[\#(agents)]\#(list)}"#)
		}
		for step in 1...36 {
			grow(step)
			if step % 2 == 0 { working(todos: step >= 10) }
			// Every third step comes in the same frame as the one before.
			guard step % 3 != 2 else { continue }
			for _ in 0..<3 {
				window.displayIfNeeded()
				RunLoop.main.run(until: .now + 0.05)
			}
			guard left < 12 else { return fail("last line", "at step \(step) the last line is \(Int(left)) below the visible rect") }
		}
		settle(window)
		guard left < 12 else { return fail("last line", "after the reply the last line is \(Int(left)) below the visible rect") }
		// Up as a reader goes up, two pages: the transcript takes the reader's own scrolling.
		let clip = scroll.contentView
		scroll.scrollPageUp(nil)
		scroll.scrollPageUp(nil)
		settle(window)
		let read = clip.bounds.minY
		guard left > 300 else { return fail("last line", "a scroll up did not leave the end (\(Int(left)) above it)") }
		for step in 37...50 {
			grow(step)
			if step % 2 == 0 { working(todos: true) }
			window.displayIfNeeded()
			RunLoop.main.run(until: .now + 0.05)
		}
		settle(window)
		guard abs(clip.bounds.minY - read) < 2, left > 300 else { return fail("last line", "more pulled the reader from \(Int(read)) to \(Int(clip.bounds.minY)), \(Int(left)) above the end") }
		remote.demo(11, reply: nil)
		print("check last line: ok")
		return true
	}

	/// What the list noted of its end's row, in the build that notes it.
	private static func notes(of list: TranscriptView) -> String {
		#if DEBUG
			list.tailNotes.joined(separator: ", ")
		#else
			""
		#endif
	}

	/// Every row is drawn once, where it stands, while a long conversation of an agent's work goes on, earlier pages come
	/// in above and the reader goes up and down in it: rows once piled up at both edges of the sight, those of a busy
	/// session until nothing could be read.
	private static func noRowIsDrawnOverAnother() -> Bool {
		let lines = Stretch.messages(330)
		var (earlier, live) = (Array(lines[0..<200]), Array(lines[240...]))
		let remote = Remote(name: "studio", copy: "check-\(UUID().uuidString)", connection: Connection(watching: []) { Scripted.link() })
		let status = #"{"title":"Review the Mac app","model":{"provider":"anthropic","id":"o","name":"Opus 5.6"},"working":true}"#
		remote.demo(11, entries: "[\(lines[200..<240].joined(separator: ","))]", status: status, reply: nil, tools: [:], hasMore: true)
		let computer = Computer(.here, remote: remote)
		Task { await remote.start() }
		let workspace = Workspace()
		workspace.open(.session(computer: computer.id, conversation: nil, pid: 11))
		let host = NSHostingView(rootView: DeskWindow(desk: Desk(computers: [computer]), workspace: workspace).tint(.accent))
		let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
		window.isReleasedWhenClosed = false
		window.contentView = host
		window.orderFrontRegardless()
		defer { window.close() }
		settle(window)
		guard let list = host.descendants(TranscriptView.self).filter { !$0.isHiddenOrHasHiddenAncestor }.first else { return fail("piled", "no conversation shows") }
		var failed: [String] = []
		var steps = 0
		func look(_ at: String) {
			window.displayIfNeeded()
			RunLoop.main.run(until: .now + 0.016)
			steps += 1
			if let first = list.piled.first { failed.append("\(at): \(first) (\(list.piled.count) in all)") }
		}
		func hand(_ distance: CGFloat, _ at: String) {
			NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: list)
			for _ in 0..<6 {
				pull(list, by: distance / 6)
				look(at)
			}
			NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: list)
		}
		for round in 0..<80 {
			// The agent goes on: a word, a word, an entry.
			for word in 1...2 {
				remote.demo(11, reply: [(.text, String(repeating: "It says something. ", count: word * 6))])
				look("round \(round), a word came")
			}
			if !live.isEmpty { remote.demo(11, written: "[\(live.removeFirst())]") }
			remote.demo(11, reply: nil)
			look("round \(round), an entry came")
			// The reader goes up a while, reads there, comes back.
			switch round % 16 {
			case 4..<9: hand(-900, "round \(round), on the way up")
			case 12..<14: hand(1_400, "round \(round), on the way down")
			default: break
			}
			if round % 8 == 6, !earlier.isEmpty {
				let page = earlier.suffix(40)
				earlier.removeLast(page.count)
				remote.demo(11, earlier: "[\(page.joined(separator: ","))]", hasMore: !earlier.isEmpty)
				look("round \(round), an earlier page came")
			}
		}
		settle(window)
		look("at rest")
		// The lid is closed and the line breaks: once it is back, the computer sends only the newest page, which takes the
		// place of all there was, and earlier ones come in again; most of it while the window is not to be seen.
		let all = Stretch.messages(330)
		for round in 0..<12 {
			let end = 330 - (round % 3) * 8
			if round % 4 != 3 { round % 2 == 0 ? window.orderOut(nil) : window.miniaturize(nil) }
			remote.demo(11, snapshot: "[\(all[(end - 24)..<end].joined(separator: ","))]")
			RunLoop.main.run(until: .now + 0.02)
			for page in 1...5 {
				remote.demo(11, earlier: "[\(all[(end - 24 - page * 40)..<(end - 24 - (page - 1) * 40)].joined(separator: ","))]", hasMore: true)
				RunLoop.main.run(until: .now + 0.02)
				if page % 2 == 0 { hand(-700, "round \(round) away, page \(page)") }
			}
			if window.isMiniaturized { window.deminiaturize(nil) }
			window.makeKeyAndOrderFront(nil)
			look("round \(round), back after the line broke")
			settle(window)
			look("round \(round), back and at rest")
		}
		guard failed.isEmpty else { return fail("piled", "\(failed.count) of \(steps) steps; \(failed.first ?? ""); last \(failed.last ?? "")") }
		print("check piled: ok, \(steps) steps")
		return true
	}

	/// A phase the reader opens gets the room it needs at once, all of it is seen, and it stays where they pressed it; closed,
	/// the list is as it was. In the middle, at the end, and in the phase the agent is in, which grows on while it is open.
	private static func whatOpensMakesRoom() -> Bool {
		var clock = 0
		func entry(_ id: String, _ message: String) -> String {
			clock += 7
			return #"{"type":"message","id":"\#(id)","timestamp":"2026-12-29T10:\#(String(format: "%02d:%02d", clock / 60, clock % 60))Z","message":{\#(message)}}"#
		}
		func step(_ id: String) -> [String] {
			[
				entry("c\(id)", #""role":"assistant","content":[{"type":"thinking","thinking":"The suite of part \#(id) is next: it shows whether a retry still charges twice."},{"type":"toolCall","id":"call\#(id)","name":"bash","arguments":{"command":"bun test part\#(id)"}}]"#),
				entry("r\(id)", #""role":"toolResult","toolCallId":"call\#(id)","toolName":"bash","isError":false,"content":[{"type":"text","text":"12 pass, 0 fail"}]"#),
			]
		}
		let turns = (1...6).flatMap { turn in
			[entry("u\(turn)", #""role":"user","content":[{"type":"text","text":"Step \#(turn): what is left of the plan?"}]"#)] + (1...4).flatMap { step("\(turn).\($0)") }
				+ (turn == 6 ? [] : [entry("a\(turn)", #""role":"assistant","content":[{"type":"text","text":"\#(String(repeating: "Part \(turn) is done, and the retries hold. ", count: 9))"}]"#)])
		}
		let remote = Remote(name: "studio", copy: "check-\(UUID().uuidString)", connection: Connection(watching: []) { Scripted.link() })
		let status = #"{"title":"Fix the retry bug","model":{"provider":"anthropic","id":"o","name":"Opus 5.6"},"working":true}"#
		remote.demo(11, entries: "[\(turns.joined(separator: ","))]", status: status, reply: nil, tools: [:], hasMore: false)
		let computer = Computer(.here, remote: remote)
		Task { await remote.start() }
		let workspace = Workspace()
		workspace.open(.session(computer: computer.id, conversation: nil, pid: 11))
		let host = NSHostingView(rootView: DeskWindow(desk: Desk(computers: [computer]), workspace: workspace).tint(.accent))
		let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
		window.isReleasedWhenClosed = false
		window.contentView = host
		window.makeKeyAndOrderFront(nil)
		defer { window.close() }
		settle(window)
		guard let list = host.descendants(TranscriptView.self).filter({ !$0.isHiddenOrHasHiddenAncestor }).first, let table = list.documentView as? NSTableView else { return fail("opens", "no conversation shows") }
		// A question, its phase and the answer for each turn, the last one without an answer, and the end.
		guard table.numberOfRows == 18 else { return fail("opens", "\(table.numberOfRows) rows for 18") }
		var failed: [String] = []
		func high(_ row: Int) -> CGFloat { table.rect(ofRow: row).height - table.intercellSpacing.height }
		func top(_ row: Int) -> CGFloat { table.rect(ofRow: row).minY - list.contentView.bounds.minY }
		func look(_ at: String) {
			settle(window)
			if let first = list.piled.first { failed.append("\(at): \(first)") }
		}
		/// A click on the phase's line, as the window hands it on.
		func press(_ row: Int) {
			let place = table.rect(ofRow: row)
			let column = min(place.width, Transcript.column)
			let point = table.convert(CGPoint(x: place.midX - column / 2 + Transcript.side(for: place.width) + 50, y: place.minY + table.intercellSpacing.height / 2 + 13), to: nil)
			for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] { mouse(type, at: point, in: window).map { NSApp.postEvent($0, atStart: false) } }
			while let next = NSApp.nextEvent(matching: .any, until: .now + 0.2, inMode: .default, dequeue: true) { NSApp.sendEvent(next) }
		}
		func opens(_ row: Int, _ what: String) {
			let (closed, stood) = (high(row), top(row))
			press(row)
			look("\(what), opened")
			if high(row) < closed + 60 { failed.append("\(what): \(Int(high(row))) points high once opened, \(Int(closed)) before") }
			if abs(top(row) - stood) > 2 { failed.append("\(what): it went from \(Int(stood)) to \(Int(top(row))) as it was opened") }
		}
		func closes(_ row: Int, _ what: String, to closed: CGFloat) {
			press(row)
			look("\(what), closed")
			if abs(high(row) - closed) > 1 { failed.append("\(what): \(Int(high(row))) points high once closed, \(Int(closed)) at first") }
		}
		let closed = high(16)
		opens(16, "the phase the agent is in")
		for step in step("6.5") + step("6.6") {
			let before = high(16)
			remote.demo(11, written: "[\(step)]")
			look("the phase goes on while it is open")
			if high(16) < before { failed.append("the phase went from \(Int(before)) to \(Int(high(16))) points as it went on") }
		}
		closes(16, "the phase the agent is in", to: closed)
		opens(13, "a phase before it")
		closes(13, "a phase before it", to: closed)
		picture(window, "opens")
		guard failed.isEmpty else { return fail("opens", failed.prefix(6).joined(separator: "; ")) }
		print("check opens: ok")
		return true
	}

	/// Who is at the end has no "Live" to press, however they came there and whatever their hand does: it rests on the
	/// trackpad and its end is never told while replies grow and go and the room for the list changes; or they had left
	/// the end, and what was below them went, so that the end is in sight again without a move of theirs.
	private static func whoIsAtTheEndIsLive() -> Bool {
		let (window, remote, scroll, _) = longConversation()
		defer { window.close() }
		guard let list = scroll as? TranscriptView, let paper = list.documentView else { return fail("at the end", "no conversation shows") }
		var left: CGFloat { paper.frame.height - list.contentView.bounds.maxY }
		var failed: [String] = []
		func says(_ paragraphs: Int) { remote.demo(11, reply: [(.text, (0..<paragraphs).map { "Paragraph \($0) of a reply that takes some room." }.joined(separator: "\n\n"))]) }
		func look(_ at: String) {
			window.displayIfNeeded()
			RunLoop.main.run(until: .now + 0.02)
			if !list.followsEnd { failed.append("\(at): \"Live\" showed \(Int(left)) points above the end") }
		}
		settle(window)
		let key = Drafts.key(computer: Place.here.id, session: remote.session(11))
		for round in 1...6 {
			NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: list)
			for paragraphs in 1...8 {
				says(paragraphs)
				look("round \(round), a hand rests, the reply grows")
			}
			remote.demo(11, reply: nil)
			look("round \(round), a hand rests, the reply went")
			Drafts.shared[key].text = round % 2 == 1 ? "One\ntwo\nthree\nfour" : ""
			look("round \(round), a hand rests, the field changed its height")
		}
		NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: list)
		settle(window)

		says(14)
		settle(window)
		NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: list)
		for _ in 0..<6 { pull(list, by: -25) }
		NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: list)
		settle(window)
		if list.followsEnd { failed.append("150 points up by hand, it still followed the end") }
		remote.demo(11, reply: nil)
		settle(window)
		if left > 12 { failed.append("what was below the reader went, and the end is \(Int(left)) points away") }
		look("what was below the reader went")

		// Reading in a long reply, two screens above its end: it goes for a moment and is written on, or ends and is a
		// message of the conversation then, at once or a frame later. The reader reads on where they were.
		func long(_ words: Int) -> String { (0..<words).map { "Paragraph \($0) of a reply that is read while it is written, and takes some room." }.joined(separator: "\n\n") }
		for way in ["begun anew", "ended at once", "ended a frame before its message"] {
			remote.demo(11, reply: [(.text, long(70))])
			list.scrollToEndOfDocument(nil)
			settle(window)
			list.scrollPageUp(nil)
			list.scrollPageUp(nil)
			settle(window)
			let read = list.contentView.bounds.minY
			if list.followsEnd || left < 300 { failed.append("\(way): two pages up did not leave the end") }
			let entry = #"{"type":"message","id":"long-\#(way.count)","timestamp":"2026-12-29T11:00:00Z","message":{"role":"assistant","content":[{"type":"text","text":\#(String(decoding: (try? JSONEncoder().encode(long(70))) ?? Data(), as: UTF8.self))}]}}"#
			switch way {
			case "begun anew":
				// Again and again, for longer than the end takes to be followed.
				for step in 1...14 {
					remote.demo(11, reply: nil)
					window.displayIfNeeded()
					RunLoop.main.run(until: .now + 0.03)
					remote.demo(11, reply: [(.text, long(70 + step))])
					window.displayIfNeeded()
					RunLoop.main.run(until: .now + 0.03)
				}
			case "ended at once":
				remote.demo(11, written: "[\(entry)]")
				remote.demo(11, reply: nil)
			default:
				remote.demo(11, reply: nil)
				window.displayIfNeeded()
				RunLoop.main.run(until: .now + 0.03)
				remote.demo(11, written: "[\(entry)]")
			}
			settle(window)
			let moved = list.contentView.bounds.minY - read
			if abs(moved) > 2 || list.followsEnd { failed.append("reading in a reply that \(way): moved by \(Int(moved))\(list.followsEnd ? ", and followed the end" : "")") }
			remote.demo(11, reply: nil)
			list.scrollToEndOfDocument(nil)
			settle(window)
		}
		guard failed.isEmpty else { return fail("at the end", "\(failed.count) faults; \(failed.prefix(3).joined(separator: "; "))") }
		print("check at the end: ok")
		return true
	}

	/// "Live" never shows, and the newest line is always in sight, while the reader stays at the end of a long stretch of
	/// an agent's work (Stretch: made up, in the shape of a real one), each reply streamed in many steps, tools between.
	/// Meanwhile the to-dos come and grow, the message field grows and shrinks, the window goes to the background and
	/// comes back, a page comes in above, the owner sends a message while the reply grows (the list glides to its end),
	/// and the trackpad is touched at the end, also during that glide. After every step: the list follows the end, its
	/// end is in sight, and the end's row holds all that it shows. Each fault is counted and the first told, with where.
	private static func theLiveEndHolds() -> Bool {
		let lines = Stretch.messages(250)
		let (earlier, history, live) = (lines[0..<20], lines[20..<80], Array(lines[80...]))
		let remote = Remote(name: "studio", copy: "check-\(UUID().uuidString)", connection: Connection(watching: []) { Scripted.link() })
		let status = #""title":"Review the Mac app","model":{"provider":"anthropic","id":"o","name":"Opus 5.6"},"working":true"#
		remote.demo(11, entries: "[\(history.joined(separator: ","))]", status: "{\(status)}", reply: nil, tools: [:], hasMore: true)
		let computer = Computer(.here, remote: remote)
		Task { await remote.start() }
		let workspace = Workspace()
		workspace.open(.session(computer: computer.id, conversation: nil, pid: 11))
		let host = NSHostingView(rootView: DeskWindow(desk: Desk(computers: [computer]), workspace: workspace).tint(.accent))
		let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
		window.isReleasedWhenClosed = false
		window.contentView = host
		defer { window.close() }
		settle(window)
		settle(window)
		guard let list = host.descendants(TranscriptView.self).filter { !$0.isHiddenOrHasHiddenAncestor }.first, let table = list.documentView as? NSTableView else { return fail("live", "no conversation shows") }
		let session = remote.session(11)
		let key = Drafts.key(computer: computer.id, session: session)
		let sizer = NSHostingController(rootView: AnyView(EmptyView()))
		sizer.safeAreaRegions = []

		var faults: [String: (count: Int, first: String)] = [:]
		var steps = 0
		func fault(_ kind: String, _ what: String) {
			let known = faults[kind]
			faults[kind] = ((known?.count ?? 0) + 1, known?.first ?? what)
		}
		/// What the end's row shows needs this much: LiveTail, laid out as the list lays it out.
		func tailFits() -> (needs: CGFloat, has: CGFloat) {
			let last = table.numberOfRows - 1
			let width = table.tableColumns.first?.width ?? table.bounds.width
			sizer.rootView = AnyView(
				VStack(alignment: .leading, spacing: 13) { LiveTail(session: session, isAtEnd: true) }
					.frame(maxWidth: Transcript.column, alignment: .leading)
					.padding(.horizontal, Transcript.side(for: width))
					.frame(maxWidth: .infinity))
			let needs = ceil(sizer.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height)
			return (needs, last >= 0 ? table.rect(ofRow: last).height - table.intercellSpacing.height : 0)
		}
		/// A frame or more as the owner sees them, then what they would see.
		func look(_ at: String, frames: Int = 1) {
			for _ in 0..<frames {
				window.displayIfNeeded()
				RunLoop.main.run(until: .now + 0.016)
			}
			steps += 1
			if !list.followsEnd { fault("live", "\"Live\" showed \(at)") }
			let left = table.frame.height - list.contentView.bounds.maxY
			if left > 12 { fault("end", "the end was \(Int(left)) points below the sight \(at)") }
			// What the end's row shows, as it was laid out in the row itself: more than the row is cut off. Beside it, what a
			// sizer of the check's own makes of it, told only, as its surroundings are not the window's.
			let has = table.numberOfRows > 0 ? table.rect(ofRow: table.numberOfRows - 1).height - table.intercellSpacing.height : 0
			if list.tailLaidOut > has + 1 { fault("tail", "the end's row was \(Int(has)) points high for \(Int(list.tailLaidOut)) laid out in it (a sizer of its own: \(Int(tailFits().needs))) \(at): \(notes(of: list))") }
		}
		/// The trackpad touched and let go where the reader is, as a resting hand does.
		func touch() {
			for phase in [1, 4] {
				guard let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 0, wheel2: 0, wheel3: 0) else { continue }
				wheel.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase))
				if let event = NSEvent(cgEvent: wheel) { list.scrollWheel(with: event) }
			}
		}
		func told(at index: Int) -> String {
			let tasks = index < 40 ? 0 : index < 90 ? 2 : 5
			let todos = tasks == 0 ? "" : #","todos":[{"name":"Review","tasks":[\#((0..<tasks).map { #"{"content":"Part \#($0 + 1) of the review","status":"\#($0 == 0 ? "in_progress" : "pending")"}"# }.joined(separator: ","))]}]"#
			let agents = (0..<(index / 30 % 4)).map { #"{"id":"Agent\#($0)","name":"task","status":"running","task":"Part \#($0)","doing":"read"}"# }.joined(separator: ",")
			return #"{\#(status),"agents":[\#(agents)]\#(todos)}"#
		}

		for (index, line) in live.enumerated() {
			let at = "at message \(index + 80)"
			switch index {
			case 30: Drafts.shared[key].text = "One\ntwo\nthree\nfour\nfive"
			case 50: Drafts.shared[key].text = ""
			case 60: window.orderOut(nil)
			case 66: window.makeKeyAndOrderFront(nil)
			case 100: remote.demo(11, earlier: "[\(earlier.joined(separator: ","))]", hasMore: false)
			default: break
			}
			if index % 5 == 0 { remote.demo(11, status: told(at: index)) }
			guard let data = line.data(using: .utf8), let entry = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
				let message = entry["message"] as? [String: Any]
			else { return fail("live", "message \(index + 80) of the stretch cannot be read") }
			if message["role"] as? String == "assistant", let content = message["content"] as? [[String: Any]] {
				// Its blocks as the reply writes them: what it thinks, what it says, the tools it calls.
				let blocks: [(BlockKind, String)] = content.compactMap { block in
					switch block["type"] as? String {
					case "thinking": (block["thinking"] as? String).map { (.thinking, $0) }
					case "text": (block["text"] as? String).map { (.text, $0) }
					case "toolCall": (block["name"] as? String).map { (.call, $0) }
					default: nil
					}
				}
				let total = blocks.reduce(0) { $0 + $1.1.count }
				let parts = min(24, max(4, total / 150))
				for part in 1...parts {
					var left = total * part / parts
					let shown: [(BlockKind, String)] = blocks.compactMap { kind, text in
						guard left > 0 else { return nil }
						defer { left -= text.count }
						return (kind, String(text.prefix(left)))
					}
					remote.demo(11, reply: shown)
					// The owner sends a message while the reply grows: the list glides to the end meanwhile, and a resting
					// hand touches the trackpad in the middle of that glide.
					if part == 2, index % 40 == 20 { session.send("And keep the old behaviour for the leak test, round \(index).") }
					if part == 3, index % 40 == 20 { touch() }
					// Now and then two steps come within one frame.
					if part % 3 == 1 { continue }
					look("\(at), step \(part) of \(parts) of its reply")
				}
				if index % 7 == 3 { touch() }
			}
			remote.demo(11, written: "[\(line)]")
			remote.demo(11, reply: nil)
			look(at)
		}
		settle(window)
		look("after the stretch")
		let told = faults.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value.count) of \(steps) steps, first \($0.value.first)" }
		guard told.isEmpty else { return fail("live", told.joined(separator: "; ")) }
		print("check live: ok, \(steps) steps over \(live.count) messages")
		return true
	}

	/// Back and forth between two long conversations, ten times: each shows as it was left from the first frame it draws,
	/// one read at its end at its end, the other with the row under the eye where it was; the computer sending a
	/// conversation again with the same rows, as its snapshot does after the kept copy showed, moves nothing. What an agent
	/// wrote out of sight is there from the first frame too.
	private static func switchingShowsItAsLeft() -> Bool {
		let remote = Remote(name: "studio", copy: "check-\(UUID().uuidString)", connection: Connection(watching: []) { Scripted.link(conversations: true) })
		func said(_ prefix: String) -> String {
			let all = (1...24).flatMap { number in
				["user", "assistant"].map { role in
					#"{"type":"message","id":"\#(prefix)\#(role)\#(number)","timestamp":"2026-12-29T10:00:00Z","message":{"role":"\#(role)","content":[{"type":"text","text":"\#(String(repeating: "\(prefix) message \(number) says something of some length. ", count: 12))"}]}}"#
				}
			}
			return "[\(all.joined(separator: ","))]"
		}
		let (one, two) = (said("a"), said("b"))
		let status = #"{"title":"Fix the retry bug","model":{"provider":"anthropic","id":"o","name":"Opus 5.6"}}"#
		remote.demo(11, conversation: "s11", entries: one, status: status, reply: nil, tools: [:], hasMore: false)
		remote.demo(12, conversation: "s12", entries: two, status: status, reply: nil, tools: [:], hasMore: false)
		let computer = Computer(.here, remote: remote)
		Task { await remote.start() }
		let workspace = Workspace()
		let (first, second) = (Item.session(computer: computer.id, conversation: nil, pid: 11), Item.session(computer: computer.id, conversation: nil, pid: 12))
		workspace.open(first)
		let host = NSHostingView(rootView: DeskWindow(desk: Desk(computers: [computer]), workspace: workspace).tint(.accent))
		let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
		window.isReleasedWhenClosed = false
		window.contentView = host
		defer { window.close() }
		settle(window)
		var showing = 11
		var list: TranscriptView? { host.descendants(TranscriptView.self).filter { !$0.isHiddenOrHasHiddenAncestor }.first { $0.shows === remote.session(showing) } }
		/// Opens a conversation, up to the first frame that is its own: SwiftUI takes a turn or two to put its list there.
		func turn(to item: Item, _ pid: Int) {
			workspace.open(item)
			showing = pid
			for _ in 0..<500 where list == nil { RunLoop.main.run(until: .now + 0.001) }
			window.displayIfNeeded()
		}
		var left: CGFloat { list.map { ($0.documentView?.frame.height ?? 0) - $0.contentView.bounds.maxY } ?? .infinity }
		// The second one is read away from its end.
		turn(to: second, 12)
		settle(window)
		list?.scrollPageUp(nil)
		list?.scrollPageUp(nil)
		settle(window)
		guard let (row, offset) = list?.readerRow else { return fail("switch", "nothing in sight in the second conversation") }
		var moved: [String] = []
		for round in 1...10 {
			turn(to: first, 11)
			let drawn = left
			if (list?.documentView?.frame.height ?? 0) < 3000 { moved.append("round \(round): the first drew only \(Int(list?.documentView?.frame.height ?? 0)) points of itself") }
			if drawn > 12 { moved.append("round \(round): the first drew \(Int(drawn)) points above its end") }
			settle(window)
			remote.demo(11, snapshot: one)
			settle(window)
			if abs(left - drawn) > 1 { moved.append("round \(round): the first moved \(Int(left - drawn)) points after it drew") }
			turn(to: second, 12)
			let place = list?.offset(of: row)
			if place.map({ abs($0 - offset) > 1 }) ?? true { moved.append("round \(round): the second drew its row \(place.map { String(Int($0)) } ?? "out of sight") points below the top, not \(Int(offset))") }
			settle(window)
			remote.demo(12, snapshot: two)
			settle(window)
			if let now = list?.offset(of: row), let place, abs(now - place) > 1 { moved.append("round \(round): the second moved \(Int(now - place)) points after it drew") }
		}
		turn(to: first, 11)
		settle(window)
		let height = list?.documentView?.frame.height ?? 0
		turn(to: second, 12)
		settle(window)
		remote.demo(11, written: #"[{"type":"message","id":"meanwhile","timestamp":"2026-12-29T10:05:00Z","message":{"role":"assistant","content":[{"type":"text","text":"\#(String(repeating: "This came while another one showed. ", count: 12))"}]}}]"#)
		settle(window)
		// Its views are updated out of sight too, after the list heard of it.
		remote.demo(11, status: #"{"title":"Fix the retry bug","working":true,"model":{"provider":"anthropic","id":"s","name":"Sonnet 5.6"}}"#)
		settle(window)
		turn(to: first, 11)
		if (list?.documentView?.frame.height ?? 0) < height + 20 { moved.append("what came out of sight was not in the first frame") }
		if left > 12 { moved.append("with what came out of sight the first drew \(Int(left)) points above its end") }
		settle(window)
		turn(to: second, 12)
		settle(window)
		// Left ones stay in the window, hidden, each once, and take nothing in.
		let lists = host.descendants(TranscriptView.self)
		if lists.contains(where: { $0.isAway != $0.isHiddenOrHasHiddenAncestor }) { moved.append("a list out of sight goes on, or the one in sight waits") }
		if lists.count > 2 { moved.append("\(lists.count) lists are in the window for two conversations") }
		if let shown = list, abs(shown.frame.width - (shown.superview?.bounds.width ?? 0)) > 1 { moved.append("the list is \(Int(shown.frame.width)) wide in \(Int(shown.superview?.bounds.width ?? 0))") }
		guard moved.isEmpty else { return fail("switch", "\(moved.count) moves; \(moved.prefix(3).joined(separator: "; "))") }
		print("check switch: ok")
		return true
	}

	/// Dark turns light while one conversation shows and another waits out of sight: both look as if they were opened in
	/// that light, letter for letter.
	private static func theLightChanges() -> Bool {
		let said = """
			## What I found\n\nThe pool starts **once for each file**. See `pool.ts` and [the docs](https://example.com):\n\n- one\n- *two* of them\n\n1. Create it\n\n> A pool holds its workers.\n\n```ts\nexport const pool = createPool({ size: 4 }); // the only one\n```\n\n| File | Before |\n| --- | --- |\n| `a.ts` | 41 s |
			"""
		let entries = { (prefix: String) in
			"[" + ["user", "assistant"].map { role in #"{"type":"message","id":"\#(prefix)\#(role)","timestamp":"2026-12-29T10:00:00Z","message":{"role":"\#(role)","stopReason":"stop","content":[{"type":"text","text":"\#(said.replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: "\\n"))"}]}}"# }.joined(separator: ",") + "]"
		}
		/// The light of each view from a text up to the window, for when they do not agree.
		var lights: [String] = []
		func pictures(from first: NSAppearance.Name) -> [NSBitmapImageRep]? {
			let remote = Remote(name: "studio", copy: "check-\(UUID().uuidString)", connection: Connection(watching: []) { Scripted.link(conversations: true) })
			let status = #"{"title":"Fix the retry bug","model":{"provider":"anthropic","id":"o","name":"Opus 5.6"}}"#
			for (pid, prefix) in [(11, "a"), (12, "b")] { remote.demo(pid, conversation: "s\(pid)", entries: entries(prefix), status: status, reply: nil, tools: [:], hasMore: false) }
			let computer = Computer(.here, remote: remote)
			Task { await remote.start() }
			let workspace = Workspace()
			let host = NSHostingView(rootView: DeskWindow(desk: Desk(computers: [computer]), workspace: workspace).tint(.accent))
			let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 800), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
			window.isReleasedWhenClosed = false
			window.contentView = host
			// On screen, as the user's: AppKit tells the views of a window that never showed of no other light.
			window.orderFrontRegardless()
			defer { window.close() }
			func picture() -> NSBitmapImageRep? {
				host.descendants(TranscriptView.self).first { !$0.isHiddenOrHasHiddenAncestor }.flatMap(cachedPicture)
			}
			window.appearance = NSAppearance(named: first)
			for pid in [11, 12] {
				workspace.open(.session(computer: computer.id, conversation: nil, pid: pid))
				settle(window)
				settle(window)
				_ = picture()
			}
			window.appearance = NSAppearance(named: .aqua)
			settle(window)
			guard let shown = picture() else { return nil }
			lights = sequence(first: host.descendants(PieceView.self).first { !$0.isHiddenOrHasHiddenAncestor } as NSView?, next: { $0?.superview }).compactMap { $0 }
				.map { "\(type(of: $0)) \($0.effectiveAppearance.name.rawValue)\($0.appearance == nil ? "" : ", its own")" }
			workspace.open(.session(computer: computer.id, conversation: nil, pid: 11))
			settle(window)
			return picture().map { [shown, $0] }
		}
		guard let turned = pictures(from: .darkAqua) else { return fail("light", "no conversation shows") }
		let after = lights
		guard let fresh = pictures(from: .aqua) else { return fail("light", "no conversation shows") }
		for (what, turned, fresh) in [("the one that showed", turned[0], fresh[0]), ("the one out of sight", turned[1], fresh[1])] {
			guard turned.pixelsWide == fresh.pixelsWide, turned.pixelsHigh == fresh.pixelsHigh else { return fail("light", "\(what) has another size") }
			var (other, inked) = (0, 0)
			for y in stride(from: 0, to: fresh.pixelsHigh, by: 3) {
				for x in stride(from: 0, to: fresh.pixelsWide, by: 3) {
					guard let now = turned.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), let wanted = fresh.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
					if wanted.alphaComponent > 0.5 { inked += 1 }
					if abs(now.redComponent - wanted.redComponent) + abs(now.greenComponent - wanted.greenComponent) + abs(now.blueComponent - wanted.blueComponent) + abs(now.alphaComponent - wanted.alphaComponent) > 0.2 { other += 1 }
				}
			}
			guard inked > 500 else { return fail("light", "\(what) drew only \(inked) points") }
			if other > inked / 200 {
				for (picture, name) in [(turned, "light-turned"), (fresh, "light-fresh")] {
					try? picture.representation(using: .png, properties: [:])?.write(to: (Run.folder ?? .temporaryDirectory).appending(path: "\(name).png"))
				}
				return fail("light", "\(what) is not as one opened in the light in \(other) points, of \(inked) drawn: \(after.joined(separator: " < "))")
			}
		}
		print("check light: ok")
		return true
	}

	/// A drag selects from the letter it begins at to the one it is at: past the end of a line to the end of that line, not
	/// of its paragraph; from beside the text as well; and over rows that scroll away under it.
	private static func aDragSelectsWhatItCovers() -> Bool {
		let (window, _, scroll, _) = longConversation()
		defer { window.close() }
		guard let scroll else { return fail("select", "no conversation shows") }
		func shown() -> [PieceView] {
			let sight = scroll.contentView.convert(scroll.contentView.bounds, to: nil)
			return (window.contentView?.descendants(PieceView.self) ?? []).filter { !$0.isHiddenOrHasHiddenAncestor && sight.contains($0.convert($0.bounds, to: nil)) && $0.text.length > 300 }
				.sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
		}
		guard let piece = shown().last, let selecting = piece.selecting else { 
			let there = (window.contentView?.descendants(PieceView.self) ?? []).map { "\($0.text.length) letters at \(Int($0.convert($0.bounds, to: nil).minY)), \(Int($0.bounds.height)) high" }
			return fail("select", "no whole paragraph shows in \(scroll.contentView.bounds.height): \(there.prefix(6))")
		}
		let whole = piece.text.string as NSString
		let lines = piece.rects(of: NSRange(location: 0, length: whole.length))
		guard lines.count > 3 else { return fail("select", "the paragraph has \(lines.count) lines, too few to tell") }
		func at(_ x: CGFloat, line: Int) -> CGPoint { piece.convert(CGPoint(x: x, y: lines[line].midY), to: nil) }
		/// Who got the last press, and who would after them.
		var took: [String] = []
		func drag(_ points: [CGPoint]) {
			// The window hands a press to the view under it only when it is key, which none is here: the view gets it itself.
			let pressed = window.contentView?.superview?.hitTest(points[0])
			for point in points.dropFirst() { mouse(.leftMouseDragged, at: point, in: window).map { NSApp.postEvent($0, atStart: false) } }
			mouse(.leftMouseUp, at: points[points.count - 1], in: window).map { NSApp.postEvent($0, atStart: false) }
			mouse(.leftMouseDown, at: points[0], in: window).map { pressed?.mouseDown(with: $0) }
			took = sequence(first: pressed as NSResponder?, next: { $0?.nextResponder }).prefix(9).map { $0.map { "\(type(of: $0))" } ?? "nothing" }
			while let next = NSApp.nextEvent(matching: .any, until: .now + 0.2, inMode: .default, dequeue: true) { NSApp.sendEvent(next) }
		}
		let ends = lines.map { line in piece.index(at: CGPoint(x: line.maxX - 1, y: line.midY)) }
		let from = piece.index(at: CGPoint(x: 60, y: lines[0].midY))
		var failed: [String] = []
		func expect(_ what: String, _ range: NSRange) {
			let (found, wanted) = (selecting.selected, whole.substring(with: range))
			if abs((found as NSString).length - range.length) > 1 || !wanted.hasPrefix(found.prefix(20)) {
				failed.append("\(what): \((found as NSString).length) letters from “\(found.prefix(24))”, not \(range.length) from “\(wanted.prefix(24))”, pressed on \(took.joined(separator: " < "))")
			}
			selecting.letGo()
			// Its bubble goes with the next frame, as before any hand is back.
			RunLoop.main.run(until: .now + 0.05)
			window.displayIfNeeded()
		}

		// To the right of the text, at the height of its second line.
		drag([at(60, line: 0), at(piece.bounds.width + 30, line: 1)])
		expect("past the end of a line", NSRange(location: from, length: ends[1] - from))
		// Back up, to the left of it.
		drag([at(60, line: 2), at(-30, line: 1)])
		let (begin, stop) = (piece.index(at: CGPoint(x: 0, y: lines[1].midY)), piece.index(at: CGPoint(x: 60, y: lines[2].midY)))
		expect("before the start of a line", NSRange(location: begin, length: stop - begin))
		// Begun beside the text, to the left of it: to the right the scroller is near.
		drag([at(-15, line: 0), at(-10, line: 0), at(60, line: 2)])
		expect("begun beside the text", NSRange(location: 0, length: stop))

		// What the drag began in scrolls away, and stays selected.
		guard let first = shown().first else { return fail("select", "nothing shows to scroll from") }
		let start = first.convert(CGPoint(x: 60, y: 8), to: nil)
		let begun = (first.text.string as NSString).substring(from: first.index(at: CGPoint(x: 60, y: 8)))
		selecting.begin(at: start, in: scroll)
		let clip = scroll.contentView
		NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
		for _ in 0..<12 {
			pull(scroll, by: -200)
			window.displayIfNeeded()
			RunLoop.main.run(until: .now + 0.03)
			selecting.drag(to: clip.convert(CGPoint(x: clip.bounds.midX, y: clip.bounds.minY + 40), to: nil), in: scroll)
		}
		NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
		let all = selecting.selected
		if !all.contains("Message") || all.count < 4000 { failed.append("over rows that scrolled away: \(all.count) letters") }
		let before = (first.text.string as NSString).length - (begun as NSString).length
		if before == 0 { failed.append("the drag did not begin inside a paragraph") }
		selecting.letGo()
		guard failed.isEmpty else { return fail("select", failed.joined(separator: "; ")) }
		print("check select: ok")
		return true
	}

	/// A click on a file the conversation names, written as code, opens it beside the conversation, once the computer
	/// said it is there: the conversation stays in its part, and the file shows its text in a part of its own. It is the
	/// one of the folder the session works in as it is clicked, also where the words stood there before it went to that
	/// folder. A click on another then takes the same part.
	private static func aFileLinkOpensBeside() -> Bool {
		// A session of another computer, with this Mac beside it: the file is that one's.
		let remote = Demo.remote("chat")
		let computer = Computer(.ssh("workstation"), remote: remote)
		let desk = Desk(computers: [Computer(.here, remote: Demo.remote("chat")), computer])
		let workspace = Workspace()
		workspace.open(.session(computer: computer.id, conversation: remote.sessions.first { $0.pid == 2 }?.sessionId, pid: 2))
		let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1400, height: 900), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
		window.contentView = NSHostingView(rootView: DeskWindow(desk: desk, workspace: workspace).tint(.accent))
		defer { window.close() }
		settle(window)
		settle(window)
		// The piece whose text names the file, and where the name stands.
		let linked = (window.contentView?.descendants(PieceView.self) ?? []).lazy.compactMap { piece -> (PieceView, NSRange, FileLink)? in
			var found: (NSRange, FileLink)?
			piece.text.enumerateAttribute(.link, in: NSRange(location: 0, length: piece.text.length)) { value, range, stop in
				if let url = value as? URL, let link = FileLink(url) {
					found = (range, link)
					stop.pointee = true
				}
			}
			return found.map { (piece, $0.0, $0.1) }
		}.first
		guard let (piece, range, link) = linked, let rect = piece.rects(of: range).first else { return fail("file link", "no text of the conversation names a file") }
		let folder = "/home/a/media/packages/media/test"
		remote.demo(2, movesTo: folder)
		settle(window)
		let point = piece.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil)
		// A finger on a trackpad moves the pointer a little as it presses: it is a click all the same.
		let trembled = CGPoint(x: point.x + 1.5, y: point.y - 1)
		// The window hands a press to the view under it only when it is key, which none is here: the view gets it itself.
		let pressed = window.contentView?.superview?.hitTest(point)
		mouse(.leftMouseDragged, at: trembled, in: window).map { NSApp.postEvent($0, atStart: false) }
		mouse(.leftMouseUp, at: trembled, in: window).map { NSApp.postEvent($0, atStart: false) }
		mouse(.leftMouseDown, at: point, in: window).map { pressed?.mouseDown(with: $0) }
		let wanted = remote.whole(link.path, in: folder)
		guard waits(window, until: { workspace.parts.contains { $0.item?.path == wanted && $0.item?.computer == computer.id } }) else {
			return fail("file link", "a click on \(link.path) did not open \(wanted ?? "a file"): the parts show \(workspace.parts.map { String(describing: $0.item) })")
		}
		guard workspace.parts.count == 2, workspace.parts.contains(where: { if case .session = $0.item { true } else { false } }) else {
			return fail("file link", "the conversation is not beside the file: \(workspace.parts.map { String(describing: $0.item) })")
		}
		guard waits(window, until: { (window.contentView?.descendants(NSTextView.self) ?? []).contains { $0.string.contains("sharedPool") } }) else {
			return fail("file link", "the file's text does not show")
		}
		picture(window, "check-file-link")
		// Another file takes the part that shows files.
		workspace.openAside(.file(computer: computer.id, path: "/home/a/media/REPORT.md", lines: nil))
		settle(window)
		guard workspace.parts.count == 2, workspace.parts.contains(where: { $0.item?.path == "/home/a/media/REPORT.md" }) else {
			return fail("file link", "a second file did not take the part of the first: \(workspace.parts.map { String(describing: $0.item) })")
		}
		print("check file link: ok")
		return true
	}

	/// The pictures an agent read show in its phase, closed as it is, those of a message in it, and that of a text as large as
	/// it may be: no row grows as they come.
	private static func picturesShow() -> Bool {
		let desk = Desk(computers: [Computer(.here, remote: Demo.remote("chat"))])
		let remote = desk.computers[0].remote
		Demo.pictures(in: remote)
		let workspace = Workspace()
		workspace.open(.session(computer: desk.computers[0].id, conversation: remote.sessions.first { $0.pid == 2 }?.sessionId, pid: 2))
		let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1100, height: 1300), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
		window.contentView = NSHostingView(rootView: DeskWindow(desk: desk, workspace: workspace).tint(.accent))
		defer { window.close() }
		guard let content = window.contentView else { return fail("pictures", "no window") }
		/// Dots in the blue of the line each of them has, as the screen shows them: once, since it takes the view apart.
		func lines() -> Int {
			guard let picture = composited(content, scale: 1), let bytes = picture.bitmapData else { return 0 }
			var count = 0
			for y in 0..<picture.pixelsHigh {
				for x in 275..<picture.pixelsWide {
					let dot = bytes + y * picture.bytesPerRow + x * 4
					if Int(dot[2]) - Int(dot[0]) > 153, Int(dot[2]) - Int(dot[1]) > 76 { count += 1 }
				}
			}
			return count
		}
		func height() -> CGFloat { content.firstDescendant(NSTableView.self)?.bounds.height ?? 0 }
		settle(window)
		let before = height()
		for _ in 0..<5 { settle(window) }
		let after = height()
		guard abs(after - before) < 1, before > 0 else { return fail("pictures", "the conversation grew from \(before) to \(after) as they came") }
		let shown = lines()
		picture(window, "check-pictures")
		// The large one has some 1100, the small ones together 700, links and icons as many: without either, it is less.
		guard shown > 2000 else { return fail("pictures", "the pictures do not show: \(shown) dots of their lines") }
		print("check pictures: ok")
		return true
	}

	/// A press and its end a little beside it, as a finger on a trackpad does, on the first link `wanted` takes: the view under
	/// it gets it, as the window would give it. Whether there is such a link.
	private static func click(onLink wanted: (URL) -> Bool, in window: NSWindow) -> Bool {
		for piece in window.contentView?.descendants(PieceView.self) ?? [] {
			var place: CGRect?
			piece.text.enumerateAttribute(.link, in: NSRange(location: 0, length: piece.text.length)) { value, range, _ in if place == nil, let url = value as? URL, wanted(url) { place = piece.rects(of: range).first } }
			guard let place else { continue }
			// On the last letter of it: the letter nearest that is the one after.
			let point = piece.convert(CGPoint(x: place.maxX - 2, y: place.midY), to: nil)
			let beside = CGPoint(x: point.x - 1.5, y: point.y + 1)
			let pressed = window.contentView?.superview?.hitTest(point)
			mouse(.leftMouseDragged, at: beside, in: window).map { NSApp.postEvent($0, atStart: false) }
			mouse(.leftMouseUp, at: beside, in: window).map { NSApp.postEvent($0, atStart: false) }
			mouse(.leftMouseDown, at: point, in: window).map { pressed?.mouseDown(with: $0) }
			return true
		}
		return false
	}

	/// In a reply, a link to a file opens that file beside the conversation, and one to a website opens the browser. The
	/// browser only on the machines that build the app: nobody else wants a page to open as they run the checks.
	private static func linksOfAReplyOpen() -> Bool {
		let remote = Demo.remote("chat")
		let computer = Computer(.ssh("workstation"), remote: remote)
		Demo.pictures(in: remote)
		let workspace = Workspace()
		workspace.open(.session(computer: computer.id, conversation: remote.sessions.first { $0.pid == 2 }?.sessionId, pid: 2))
		let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1400, height: 1000), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
		window.contentView = NSHostingView(rootView: DeskWindow(desk: Desk(computers: [computer]), workspace: workspace).tint(.accent))
		defer { window.close() }
		settle(window)
		settle(window)
		guard click(onLink: { FileLink($0)?.path == "plots/floor.png" }, in: window) else { return fail("links", "the reply has no link to the chart") }
		guard waits(window, until: { workspace.parts.contains { $0.item?.path == "/home/a/media/plots/floor.png" && $0.item?.computer == computer.id } }) else {
			return fail("links", "a click on the chart's link opened no file: \(workspace.parts.map { String(describing: $0.item) })")
		}
		if ProcessInfo.processInfo.environment["CI"] != nil {
			func browsers() -> Int { NSWorkspace.shared.runningApplications.count { $0.bundleIdentifier == "com.apple.Safari" } }
			let before = browsers()
			guard click(onLink: { $0.scheme == "https" }, in: window) else { return fail("links", "the reply has no link to a website") }
			guard waits(window, until: { browsers() > before }) else { return fail("links", "a click on a website's link opened no browser (\(before) before)") }
		}
		print("check links: ok")
		return true
	}

	private static func mouse(_ type: NSEvent.EventType, at point: CGPoint, in window: NSWindow) -> NSEvent? {
		NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)
	}

	/// A picture dropped on the message field itself is a picture of the message, not its path in the text: as a file
	/// from Finder, and as picture data, as a browser gives one. The drop goes to the view AppKit would give it, found as
	/// AppKit does. A promised file, as the screenshot thumbnail gives one, needs a real drag: AppKit refuses it here.
	private static func aDropOnTheFieldIsAPicture() -> Bool {
		let (window, remote, _, _) = longConversation()
		defer { window.close() }
		let session = remote.session(11)
		let key = Drafts.key(computer: Place.here.id, session: session)
		Drafts.shared[key] = Drafts.Draft()
		settle(window)
		guard let field = window.firstResponder as? NSTextView else { return fail("drop", "the message field does not have the keyboard: \(String(describing: window.firstResponder))") }
		let files: [NSPasteboard.PasteboardType] = [.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
		let point = field.convert(NSPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil)
		// As AppKit finds who gets a drag: from the front to the back, the innermost view first.
		func taker(in view: NSView) -> NSView? {
			guard !view.isHidden, view.bounds.contains(view.convert(point, from: nil)) else { return nil }
			for child in view.subviews.reversed() { if let found = taker(in: child) { return found } }
			return view.registeredDraggedTypes.contains(where: files.contains) ? view : nil
		}
		guard let target = window.contentView.flatMap(taker) else { return fail("drop", "nothing takes a file over the field") }
		guard !(target is NSText) else { return fail("drop", "the message field itself takes files") }
		let png = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 30, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?.representation(using: .png, properties: [:])
		let file = FileManager.default.temporaryDirectory.appending(path: "drop-\(UUID().uuidString).png")
		guard let png, (try? png.write(to: file)) != nil else { return fail("drop", "no picture to drop") }
		let destination: any NSDraggingDestination = target
		func drop(_ objects: [any NSPasteboardWriting]) -> Bool {
			let pasteboard = NSPasteboard(name: .drag)
			pasteboard.clearContents()
			pasteboard.writeObjects(objects)
			let info = Dragging(pasteboard: pasteboard, at: point, in: window)
			_ = destination.draggingEntered?(info)
			_ = destination.draggingUpdated?(info)
			let taken = destination.prepareForDragOperation?(info) != false && destination.performDragOperation?(info) == true
			destination.concludeDragOperation?(info)
			return taken
		}
		guard drop([file as NSURL]) else { return fail("drop", "\(type(of: target)) did not take a dropped file") }
		guard waits(window, until: { Drafts.shared[key].pictures.count == 1 }) else {
			return fail("drop", "a dropped picture file left \(Drafts.shared[key].pictures.count) pictures and the text \"\(Drafts.shared[key].text)\"")
		}
		guard let picture = NSImage(data: png), drop([picture]) else { return fail("drop", "\(type(of: target)) did not take a picture") }
		guard waits(window, until: { Drafts.shared[key].pictures.count == 2 }) else {
			return fail("drop", "picture data left \(Drafts.shared[key].pictures.count) pictures and the text \"\(Drafts.shared[key].text)\"")
		}
		guard Drafts.shared[key].text.isEmpty, field.string.isEmpty else { return fail("drop", "the text holds \"\(Drafts.shared[key].text)\", the field \"\(field.string)\"") }
		print("check drop on the field: ok")
		return true
	}

	/// A drag as AppKit hands it to its target: its pasteboard, where it is, and what may be done with it.
	private final class Dragging: NSObject, NSDraggingInfo {
		let draggingPasteboard: NSPasteboard
		let draggingLocation: NSPoint
		let draggingDestinationWindow: NSWindow?
		var draggingFormation = NSDraggingFormation.default
		var animatesToDestination = false
		var numberOfValidItemsForDrop = 1

		init(pasteboard: NSPasteboard, at point: NSPoint, in window: NSWindow) {
			(draggingPasteboard, draggingLocation, draggingDestinationWindow) = (pasteboard, point, window)
		}

		var draggingSourceOperationMask: NSDragOperation { .copy }
		var draggedImageLocation: NSPoint { draggingLocation }
		var draggedImage: NSImage? { nil }
		var draggingSource: Any? { nil }
		var draggingSequenceNumber: Int { 1 }
		var springLoadingHighlight: NSSpringLoadingHighlight { .none }
		func slideDraggedImage(to _: NSPoint) {}
		func resetSpringLoading() {}
		func enumerateDraggingItems(
			options _: NSDraggingItemEnumerationOptions, for _: NSView?, classes _: [AnyClass], searchOptions _: [NSPasteboard.ReadingOptionKey: Any],
			using _: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
		) {}
	}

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

	/// A reply's formulas are drawn where they stand, light or dark, in the text's own color: one in a line sits on the
	/// line's baseline, one of its own stands between the lines of its paragraph. What is selected over them copies their
	/// TeX as written, and that is what is read aloud of them.
	private static func formulasAreDrawnAndCopiedAsWritten() -> Bool {
		let inline = #"$k \ge 2$"#
		let step = #"$\Delta = z_{\text{cand}} - z_{\text{in}}$"#
		let gate = #"$$\gamma_k = \sigma\!\left(\frac{a}{\sqrt{d}}\right), \qquad z = \gamma_k\,\Delta$$"#
		// As JSON: each backslash doubled.
		let json = { (text: String) in text.replacing("\\", with: "\\\\") }
		let reply = "\(json(inline)) is where the gate begins, and the step is \(json(step)). The gate\\n\(json(gate))\\nmixes it in."
		for appearance in [NSAppearance.Name.aqua, .darkAqua] {
			let remote = Remote(name: "studio", copy: "check-\(UUID().uuidString)", connection: Connection(watching: []) { Scripted.link() })
			let said = #"{"type":"message","id":"f1","timestamp":"2026-12-29T10:00:00Z","message":{"role":"assistant","content":[{"type":"text","text":"\#(reply)"}]}}"#
			remote.demo(11, entries: "[\(said)]", status: #"{"title":"The gate","model":{"provider":"anthropic","id":"o","name":"Opus 5.6"}}"#, reply: nil, tools: [:])
			let computer = Computer(.here, remote: remote)
			Task { await remote.start() }
			let workspace = Workspace()
			workspace.open(.session(computer: computer.id, conversation: nil, pid: 11))
			let host = NSHostingView(rootView: DeskWindow(desk: Desk(computers: [computer]), workspace: workspace).tint(.accent))
			let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
			defer { window.close() }
			window.appearance = NSAppearance(named: appearance)
			window.contentView = host
			settle(window)
			settle(window)
			let light = appearance == .aqua ? "light" : "dark"
			let pieces = host.descendants(PieceView.self).filter { !$0.isHiddenOrHasHiddenAncestor }
			guard let line = pieces.first(where: { $0.text.source.contains(inline) }), let block = pieces.first(where: { $0.text.source == gate }), let selecting = line.selecting else {
				return fail("formulas", "\(light): no formula shows: \(pieces.map { $0.text.source.prefix(30) })")
			}
			// Drawn, not written: each formula is one letter of its text.
			guard !line.text.string.contains("\\ge"), block.text.length == 1 else { return fail("formulas", "\(light): a formula shows as its source") }
			guard line.accessibilityValue() as? String == line.text.source else { return fail("formulas", "\(light): what is read aloud is not the TeX") }
			selecting.select(from: (line, 0), to: (block, 1))
			let copied = selecting.selected
			selecting.letGo()
			guard copied.contains(inline), copied.contains(step), copied.hasSuffix(gate) else { return fail("formulas", "\(light): copied “\(copied)”") }
			// Between the lines of its paragraph, below the first and above the last, taller than a line.
			let (shown, around) = (block.convert(block.bounds, to: nil), pieces.filter { $0.text.source.hasPrefix(inline) || $0.text.source == "mixes it in." }.map { $0.convert($0.bounds, to: nil) })
			guard around.count == 2, around.allSatisfy({ !$0.intersects(shown) }), shown.height > 1.6 * line.firstBaselineOffsetFromTop else {
				return fail("formulas", "\(light): the block stands at \(shown), its paragraph at \(around)")
			}
			// The first formula's ink, in the picture: there, in the text's color, and from the line's baseline down by as much
			// as its ≥ hangs below it.
			guard let content = window.contentView, let picture = composited(content, scale: 2) else { return fail("formulas", "no picture") }
			let letter = (line.text.string as NSString).range(of: "\u{FFFC}")
			guard let place = line.rects(of: letter).first.map({ line.convert($0, to: content) }) else { return fail("formulas", "\(light): the formula has no place") }
			let top = content.isFlipped ? place.minY : content.bounds.height - place.maxY
			let left = line.convert(CGPoint.zero, to: content).x
			func brightness(_ x: CGFloat, _ y: CGFloat) -> CGFloat? {
				guard let dot = picture.colorAt(x: Int(x * 2), y: Int(y * 2))?.usingColorSpace(.sRGB) else { return nil }
				return 0.2126 * dot.redComponent + 0.7152 * dot.greenComponent + 0.0722 * dot.blueComponent
			}
			guard let ground = brightness(left - 6, top + place.height / 2) else { return fail("formulas", "no ground") }
			var (inked, bottom): (Int, CGFloat) = (0, 0)
			for y in stride(from: top, to: top + place.height, by: 0.5) {
				for x in stride(from: place.minX, to: place.maxX, by: 0.5) where abs((brightness(x, y) ?? ground) - ground) > 0.4 {
					inked += 1
					bottom = max(bottom, y)
				}
			}
			let first = line.convert(CGPoint(x: 0, y: line.firstBaselineOffsetFromTop), to: content)
			let baseline = content.isFlipped ? first.y : content.bounds.height - first.y
			let em = Lettering.text(16.5).pointSize
			guard inked > 40 else { return fail("formulas", "\(light): the formula is not drawn: \(inked) dots of ink") }
			guard abs(bottom - (baseline + 0.136 * em)) < 1.5 else { return fail("formulas", "\(light): its ink ends at \(bottom), the line's baseline is at \(baseline)") }
		}
		print("check formulas: ok")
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

	/// A time that ticks takes the place a plain text of it would in a row aligned by the first baseline, as the sidebar's
	/// are: the same height, on the same line, light and dark, at two sizes.
	private static func aTimeSitsAsText() -> Bool {
		final class Box { var frame = CGRect.zero }
		for appearance in [NSAppearance.Name.aqua, .darkAqua] {
			for size in [11.0, 13.0] {
				func row(_ time: some View) -> (height: CGFloat, frame: CGRect) {
					let box = Box()
					let host = NSHostingView(rootView: HStack(alignment: .firstTextBaseline, spacing: 6) {
						Text("media").font(.system(size: size + 2, weight: .semibold))
						time.font(.system(size: size).monospacedDigit())
							.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { box.frame = $0 }
					}
					.fixedSize())
					host.appearance = NSAppearance(named: appearance)
					let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 80), styleMask: [.borderless], backing: .buffered, defer: false)
					window.contentView = host
					defer { window.close() }
					settle(window)
					return (host.fittingSize.height, box.frame)
				}
				let ticking = row(Elapsed(since: (Date.now.timeIntervalSince1970 - 125) * 1000))
				let plain = row(Text("2m"))
				guard abs(ticking.height - plain.height) < 0.5, abs(ticking.frame.minY - plain.frame.minY) < 0.5, abs(ticking.frame.height - plain.frame.height) < 0.5 else {
					return fail("time", "at \(Int(size)) points, \(appearance.rawValue): a ticking time's row is \(ticking.height) high, its time at \(ticking.frame.minY) and \(ticking.frame.height) high; a plain text's \(plain.height), \(plain.frame.minY), \(plain.frame.height)")
				}
			}
		}
		print("check time: ok")
		return true
	}

	/// The same words wait three times, numbered: one opens as a field in its place, another is taken back by its number;
	/// its words come back to the message field once, the others wait on, and nothing goes again.
	private static func theSameWordsWaitApart() -> Bool {
		let (window, session, hub, computer) = numbered(changes: true)
		defer { window.close() }
		let words = "Run the payment tests again"
		guard waits(window, until: { session.canEditWaiting && session.canRemoveWaiting }) else { return fail("same words", "the session never said it changes and takes back by number") }
		let key = Drafts.key(computer: computer, session: session)
		// The checks share one session: each begins with an empty message field.
		Drafts.shared[key] = Drafts.Draft()
		// The third goes with a picture: taken back, it brings it back too.
		let photo = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?.representation(using: .jpeg, properties: [:]) ?? Data()
		session.send(words)
		session.send(words)
		session.send(words, images: [photo])
		guard waits(window, until: { session.outbox.count == 3 && session.outbox.allSatisfy(\.isTaken) }) else {
			return fail("same words", "\(session.outbox.count) messages wait, \(session.outbox.count { $0.isTaken }) of them on the PC")
		}
		let (first, second, third) = (session.outbox[0], session.outbox[1], session.outbox[2])
		WaitingEdits.shared.asked = second.id
		Task { _ = try? await session.takeBack(third.id) }
		guard waits(window, until: { session.outbox.count == 2 && Drafts.shared[key].text.contains(words) }) else {
			return fail("same words", "taken back by its number, the third left \(session.outbox.count) waiting and the field holds \"\(Drafts.shared[key].text)\"")
		}
		settle(window)
		let field = (window.firstResponder as? NSTextView)?.string
		guard session.outbox.map(\.id) == [first.id, second.id], field == words else {
			return fail("same words", "the others wait on and the second is open: \(session.outbox.map(\.id) == [first.id, second.id]), its field holds \(field.map { "\"\($0)\"" } ?? "nothing")")
		}
		guard Drafts.shared[key].text.components(separatedBy: words).count == 2, Drafts.shared[key].pictures.count == 1, Drafts.shared[key].note == nil, hub.prompts.count == 3 else {
			return fail("same words", "the message field holds \"\(Drafts.shared[key].text)\" and \(Drafts.shared[key].pictures.count) pictures with the note \(Drafts.shared[key].note.map { "\"\($0)\"" } ?? "none"), and \(hub.prompts.count) messages went out")
		}
		picture(window, "same-words")
		print("check same words: ok")
		return true
	}

	/// A change the agent had taken already: the PC says so, the line under the message says so, and the new words are
	/// in the message field once; nothing goes again by itself.
	private static func aLateChangeComesBackOnce() -> Bool {
		let (window, session, hub, computer) = numbered(changes: false)
		defer { window.close() }
		let (words, changed) = ("Run the payment tests again", "Run only the refund tests")
		guard waits(window, until: { session.canEditWaiting }) else { return fail("late change", "the session never said it changes by number") }
		let key = Drafts.key(computer: computer, session: session)
		Drafts.shared[key] = Drafts.Draft()
		session.send(words)
		guard waits(window, until: { session.outbox.first?.isTaken == true }) else { return fail("late change", "the message never reached the PC's line") }
		WaitingEdits.shared.asked = session.outbox[0].id
		settle(window)
		guard let field = window.firstResponder as? NSTextView else { return fail("late change", "the field did not take the keyboard") }
		// Typed as the owner types: all of it replaced, then Return.
		field.selectAll(nil)
		field.insertText(changed, replacementRange: field.selectedRange())
		field.insertNewline(nil)
		guard waits(window, until: { Drafts.shared[key].text.contains(changed) }) else { return fail("late change", "the new words never came back to the message field") }
		settle(window)
		guard Drafts.shared[key].text.components(separatedBy: changed).count == 2, Drafts.shared[key].note == Origin.late, hub.prompts == [words], session.outbox.map(\.text) == [words] else {
			return fail("late change", "the message field holds \"\(Drafts.shared[key].text)\" with the note \(Drafts.shared[key].note.map { "\"\($0)\"" } ?? "none"), went out: \(hub.prompts), waiting: \(session.outbox.map(\.text))")
		}
		// The agent has it, not written down yet (its entry settles it, as Core's tests prove): the picture shows that.
		picture(window, "late-change")
		print("check late change: ok")
		return true
	}

	/// A conversation of the numbered PC, open in a window: its session, the PC, and its computer.
	private static func numbered(changes: Bool) -> (NSWindow, Session, NumberedHub, String) {
		let hub = NumberedHub(changes: changes)
		let (window, session, computer) = hub.opened(width: 1200, height: 800)
		settle(window)
		return (window, session, hub, computer)
	}

	/// Up to ten seconds for what the PC and the app do in turn.
	private static func waits(_ window: NSWindow, until done: () -> Bool) -> Bool {
		for _ in 0..<40 where !done() {
			window.displayIfNeeded()
			RunLoop.main.run(until: .now + 0.25)
		}
		return done()
	}

	/// The window as it is now, next to the checks' output. Its layers are taken out of it: the window is done with.
	private static func picture(_ window: NSWindow, _ name: String) {
		guard let folder = Run.folder, let view = window.contentView, let picture = composited(view, scale: 1), let data = picture.representation(using: .png, properties: [:]) else { return }
		do { try data.write(to: folder.appending(path: "\(name).png")) } catch { print("check \(name): no picture, \(error)") }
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
