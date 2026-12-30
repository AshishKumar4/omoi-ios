import AppKit
import OmpKit
import SwiftUI

/// The window's toolbar, the system's own: the sidebar, Back and Forward, and for what the part with the keyboard shows,
/// its conversation or terminal, a split, find, its facts and controls, and Stop while it works. Each says its key.
///
/// It reads nothing that changes, and always has the same items: macOS takes the whole bar apart and builds it anew
/// when its content is made anew, which took a third and more of a switch between two sessions. Each item reads what it
/// shows itself, and shows nothing where there is nothing.
struct DeskToolbar: ToolbarContent {
	let desk: Desk
	let workspace: Workspace

	var body: some ToolbarContent {
		ToolbarItem(placement: .navigation) { SidebarButton(workspace: workspace) }
		ToolbarItem(placement: .navigation) { WayButtons(workspace: workspace) }
		// Text, not a control: no capsule around it.
		ToolbarItem(placement: .navigation) { TitleLine(desk: desk, workspace: workspace) }
			.sharedBackgroundVisibility(.hidden)
		// The actions stand at the right edge.
		ToolbarSpacer(.flexible)
		ToolbarItem(placement: .primaryAction) { SessionFacts(desk: desk, workspace: workspace) }
			.sharedBackgroundVisibility(.hidden)
		ToolbarItem(placement: .primaryAction) { StopButton(desk: desk, workspace: workspace) }
			.sharedBackgroundVisibility(.hidden)
		ToolbarItem(placement: .primaryAction) { ShownPicker(desk: desk, workspace: workspace) }
			.sharedBackgroundVisibility(.hidden)
		ToolbarItemGroup(placement: .primaryAction) {
			SplitMenu(workspace: workspace)
			Button { workspace.isFinding = true } label: { Label("Go to", systemImage: "magnifyingglass") }
				.help("Find and go to anything (⌘K)")
			InspectorButton(desk: desk, workspace: workspace)
		}
	}
}

private struct SidebarButton: View {
	let workspace: Workspace

	var body: some View {
		Button { workspace.toggleSidebar() } label: { Label("Sidebar", systemImage: "sidebar.left") }
			.help(workspace.sidebar == .hidden ? "Show the sidebar (⌘B)" : "Hide the sidebar (⌘B)")
	}
}

private struct WayButtons: View {
	let workspace: Workspace

	var body: some View {
		ControlGroup {
			Button { workspace.back() } label: { Label("Back", systemImage: "chevron.left") }
				.disabled(!workspace.canGoBack)
				.help("Back (⌘[)")
			Button { workspace.forward() } label: { Label("Forward", systemImage: "chevron.right") }
				.disabled(!workspace.canGoForward)
				.help("Forward (⌘])")
		}
		.controlGroupStyle(.navigation)
	}
}

private struct StopButton: View {
	let desk: Desk
	let workspace: Workspace

	var body: some View {
		let focus = Focus(desk: desk, workspace: workspace)
		if focus.session?.status == .working {
			Button { focus.stop() } label: { Label("Stop", systemImage: "stop.circle") }
				.labelStyle(.iconOnly)
				.buttonStyle(.glass)
				.buttonBorderShape(.circle)
				.help("Stop what it does (⌘.)")
		}
	}
}

/// The conversation of a session or the terminal it runs in, where it has one.
private struct ShownPicker: View {
	let desk: Desk
	let workspace: Workspace

	var body: some View {
		let focus = Focus(desk: desk, workspace: workspace)
		if let row = focus.session, focus.item?.agent == nil, focus.computer?.terminal(of: row) != nil {
			Picker("Show", selection: Binding(get: { workspace.showing?.showsTerminal == true }, set: { if $0 != (workspace.showing?.showsTerminal == true) { workspace.toggleTerminal() } })) {
				Label("Conversation", systemImage: "text.bubble").tag(false)
				Label("Terminal", systemImage: "apple.terminal").tag(true)
			}
			.pickerStyle(.segmented)
			.labelStyle(.iconOnly)
			.help("Conversation or terminal (⌘J)")
		}
	}
}

private struct SplitMenu: View {
	let workspace: Workspace

	var body: some View {
		Menu {
			Button { workspace.split(.across) } label: { Label("Split Right", systemImage: "rectangle.split.2x1") }
			Button { workspace.split(.down) } label: { Label("Split Down", systemImage: "rectangle.split.1x2") }
			Divider()
			ForEach(Workspace.Shape.allCases, id: \.self) { shape in
				Button { workspace.arrange(shape) } label: { Label(shape.name, systemImage: shape.symbol) }
			}
		} label: {
			Label("Split", systemImage: "rectangle.split.2x1")
		} primaryAction: {
			workspace.split(.across)
		}
		.help("Split to the right (⌘D), down (⇧⌘D), or choose a layout")
	}
}

private struct InspectorButton: View {
	let desk: Desk
	let workspace: Workspace

	var body: some View {
		Button { workspace.inspects.toggle() } label: { Label("Inspector", systemImage: "sidebar.right") }
			.help(workspace.inspects ? "Hide the inspector (⌥⌘I)" : "Show the session's facts (⌥⌘I)")
			.disabled(Focus(desk: desk, workspace: workspace).session == nil)
	}
}

/// The window's title, for the Window menu and Mission Control. A view of its own: another title is no other window.
struct WindowTitle: View {
	let desk: Desk
	let workspace: Workspace

	var body: some View { Color.clear.navigationTitle(Focus(desk: desk, workspace: workspace).title) }
}

/// What the part with the keyboard shows, for the toolbar, the title and the menus.
@MainActor struct Focus {
	let desk: Desk
	let workspace: Workspace

	var item: Item? { workspace.showing?.item }
	var computer: Computer? { item.flatMap { desk.computer($0.computer) } }
	var session: HubSession? { item.flatMap { item in computer?.session(for: item) } }
	var terminal: Terminal? { item.flatMap { item in computer?.terminal(for: item) } }

	/// Exactly what the part draws, as its views tell: the process and conversation of the session on screen, or the
	/// window and the panes its screens draw. File > Close ends that, and nothing else.
	var drawn: Closing.What? {
		guard let item, let drawn = workspace.drawn[workspace.focus] else { return nil }
		switch item {
		case .session: return drawn.session?.what
		case .terminal: return drawn.terminal?.what
		// An agent's page ends nothing: its session is ended from the session.
		case .agent: return nil
		}
	}

	/// The window's title: the session, its agent, or the terminal; the system's own for an empty part.
	var title: String { item?.agent ?? session?.label.name ?? terminal?.title ?? "Omoi" }

	/// Quietly beside the title: the project, the computer when there are several, and a computer that is not reached.
	/// How a session stands shows in the sidebar.
	var detail: String {
		guard let computer else { return "" }
		var parts: [String] = []
		if let session {
			if item?.agent != nil { parts.append("agent of \(session.label.name)") }
			// A session named after its folder says it once.
			if session.folder != session.label.name { parts.append(session.folder) }
		} else if let terminal {
			parts.append(computer.remote.short(terminal.cwd))
		}
		if desk.computers.count > 1 { parts.append(computer.name) }
		if case .away = computer.condition { parts.append("away") } else if computer.condition == .reconnecting { parts.append("connecting") }
		return parts.joined(separator: " · ")
	}

	func stop() {
		guard let session, let computer else { return }
		Task { try? await computer.remote.interrupt(session.pid) }
	}
}

/// The title of the toolbar: what the part with the keyboard shows, and its project quietly beside it, on one line that
/// ends with "…" when the bar is narrow, and is never cut.
private struct TitleLine: View {
	let desk: Desk
	let workspace: Workspace

	var body: some View {
		let focus = Focus(desk: desk, workspace: workspace)
		let (title, detail) = (focus.title, focus.detail)
		return (Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
			+ Text(detail.isEmpty ? "" : "   \(detail)").font(.system(size: 12)).foregroundStyle(.secondary))
			.lineLimit(1)
			.truncationMode(.tail)
			.frame(minWidth: 60, maxWidth: 520, alignment: .leading)
			.help(detail.isEmpty ? title : "\(title) · \(detail)")
			.accessibilityAddTraits(.isHeader)
	}
}

/// A session's facts that fit a toolbar, as one line of text: its agents, the context it uses, what it cost. The
/// inspector beside it shows them all.
private struct SessionFacts: View {
	let desk: Desk
	let workspace: Workspace

	var body: some View {
		if let row = Focus(desk: desk, workspace: workspace).session, row.runningAgents > 0 || row.contextPercent != nil || (row.cost ?? 0) > 0 {
			Text(line(of: row)).font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).fixedSize().help(help(of: row))
		}
	}

	private func line(of row: HubSession) -> String {
		var parts: [String] = []
		if row.runningAgents > 0 { parts.append(row.runningAgents == 1 ? "1 agent" : "\(row.runningAgents) agents") }
		if let context = row.contextPercent { parts.append("\(context)%") }
		if let cost = row.cost, cost > 0 { parts.append(cost.formatted(.currency(code: "USD").precision(.fractionLength(2)))) }
		return parts.joined(separator: " · ")
	}

	private func help(of row: HubSession) -> String {
		var parts: [String] = []
		if row.runningAgents > 0 { parts.append("\(row.runningAgents) agents working") }
		if let context = row.contextPercent { parts.append("\(context)% of the context used") }
		return (parts + ["all of it in the inspector (⌥⌘I)"]).joined(separator: ", ")
	}
}

/// The row of the sidebar that a swipe beginning at this point of the window takes. What the window draws at the point
/// decides: it must be inside a list (a scroll view), and the row only counts with what shows of it inside that list,
/// so a row scrolled under the list's head or foot, or anything over it, is never taken.
@MainActor func swipedRow(at point: NSPoint, in window: NSWindow, workspace: Workspace) -> Item? {
	guard window.attachedSheet == nil, let content = window.contentView, let frame = content.superview, let hit = frame.hitTest(point),
		let list = hit as? NSScrollView ?? hit.enclosingScrollView
	else { return nil }
	// Top left first, as the rows tell where they are.
	let flip = { (rect: CGRect) in content.isFlipped ? rect : CGRect(x: rect.minX, y: content.bounds.height - rect.maxY, width: rect.width, height: rect.height) }
	let room = flip(list.convert(list.bounds, to: content))
	let spot = flip(CGRect(origin: content.convert(point, from: nil), size: .zero)).origin
	return workspace.swipeRow(at: spot, within: room)
}

/// Back and Forward by the mouse's side buttons and the trackpad's two-finger swipe, in this window only.
struct NavigationInput: NSViewRepresentable {
	let workspace: Workspace

	func makeNSView(context _: Context) -> Watcher {
		let view = Watcher()
		view.workspace = workspace
		return view
	}

	func updateNSView(_ view: Watcher, context _: Context) { view.workspace = workspace }

	static func dismantleNSView(_ view: Watcher, coordinator _: ()) { view.stop() }

	final class Watcher: NSView {
		weak var workspace: Workspace?
		private var monitor: Any?

		override func viewDidMoveToWindow() {
			super.viewDidMoveToWindow()
			stop()
			guard window != nil else { return }
			// Local monitors run on the main thread, with the window's events.
			monitor = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseDown, .scrollWheel]) { [weak self] event in
				guard let self, event.window === self.window else { return event }
				return self.handle(event)
			}
		}

		func stop() {
			if let monitor { NSEvent.removeMonitor(monitor) }
			monitor = nil
		}



		private func handle(_ event: NSEvent) -> NSEvent? {
			switch event.type {
			// Buttons 4 and 5 of a mouse.
			case .otherMouseDown where event.buttonNumber == 3:
				workspace?.back()
				return nil
			case .otherMouseDown where event.buttonNumber == 4:
				workspace?.forward()
				return nil
			case .scrollWheel:
				// A sideways swipe of two fingers that begins, as the system's "swipe between pages" has it.
				guard event.phase == .began, NSEvent.isSwipeTrackingFromScrollEventsEnabled, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) * 2 else { return event }
				// To the left over a row of the sidebar: the row goes with the fingers, and closes when let go far enough.
				if event.scrollingDeltaX < 0, let workspace, let window = event.window, let row = swipedRow(at: event.locationInWindow, in: window, workspace: workspace) {
					let start = event.locationInWindow
					event.trackSwipeEvent(options: [.lockDirection, .clampGestureAmount], dampenAmountThresholdMin: -1, max: 0) { [weak workspace] amount, phase, isComplete, stop in
						MainActor.assumeIsolated {
							guard let workspace else { return }
							// The list moved under the fingers, or something came over it: nothing closes.
							guard swipedRow(at: start, in: window, workspace: workspace) == row else {
								workspace.swiped = nil
								stop.pointee = true
								return
							}
							let isOver = phase == .ended || phase == .cancelled
							workspace.swiped = isOver ? nil : (item: row, amount: Double(-amount))
							if phase == .ended, isComplete { workspace.closesRow(row) }
						}
					}
					return nil
				}
				let goesBack = event.scrollingDeltaX > 0
				guard goesBack ? workspace?.canGoBack == true : workspace?.canGoForward == true else { return event }
				event.trackSwipeEvent(options: [.lockDirection, .clampGestureAmount], dampenAmountThresholdMin: goesBack ? 0 : -1, max: goesBack ? 1 : 0) { [weak self] _, phase, isComplete, _ in
					guard phase == .ended, isComplete else { return }
					MainActor.assumeIsolated { if goesBack { self?.workspace?.back() } else { self?.workspace?.forward() } }
				}
				return nil
			default: return event
			}
		}
	}
}
