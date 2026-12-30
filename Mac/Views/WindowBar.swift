import AppKit
import OmpKit
import SwiftUI

/// The window's toolbar, the system's own: the sidebar, Back and Forward, and for what the part with the keyboard shows,
/// its conversation or terminal, a split, find, its facts and controls, and Stop while it works. Each says its key.
struct DeskToolbar: ToolbarContent {
	let desk: Desk
	let workspace: Workspace

	private var focus: Focus { Focus(desk: desk, workspace: workspace) }

	var body: some ToolbarContent {
		ToolbarItem(placement: .navigation) {
			Button { workspace.toggleSidebar() } label: { Label("Sidebar", systemImage: "sidebar.left") }
				.help(workspace.sidebar == .hidden ? "Show the sidebar (⌘B)" : "Hide the sidebar (⌘B)")
		}
		ToolbarItem(placement: .navigation) {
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
		ToolbarItemGroup(placement: .primaryAction) {
			if let row = focus.session, focus.item?.agent == nil, focus.computer?.terminal(of: row) != nil {
				Picker("Show", selection: Binding(get: { workspace.showing?.showsTerminal == true }, set: { if $0 != (workspace.showing?.showsTerminal == true) { workspace.toggleTerminal() } })) {
					Label("Conversation", systemImage: "text.bubble").tag(false)
					Label("Terminal", systemImage: "apple.terminal").tag(true)
				}
				.pickerStyle(.segmented)
				.help("Conversation or terminal (⌘J)")
			}
			if let row = focus.session { SessionFacts(row: row) { workspace.inspects = true } }
			if focus.session?.status == .working {
				Button { focus.stop() } label: { Label("Stop", systemImage: "stop.circle") }
					.help("Stop what it does (⌘.)")
			}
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
			Button { workspace.isFinding = true } label: { Label("Go to", systemImage: "magnifyingglass") }
				.help("Find and go to anything (⌘K)")
			Button { workspace.inspects.toggle() } label: { Label("Inspector", systemImage: "sidebar.right") }
				.help(workspace.inspects ? "Hide the inspector (⌥⌘I)" : "Show the session's facts (⌥⌘I)")
				.disabled(focus.session == nil)
		}
	}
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

	/// Below it: the project, the computer, and how it stands.
	var subtitle: String {
		guard let computer else { return desk.computers.count == 1 ? desk.computers[0].name : "" }
		var parts: [String] = []
		if let session {
			if item?.agent != nil { parts.append("agent of \(session.label.name)") }
			parts.append(session.folder)
			parts.append(computer.name)
			parts.append(session.status == .asking ? "asks you" : session.problem != nil ? "stopped" : session.status == .working ? "working" : "ready")
		} else if let terminal {
			parts.append(computer.remote.short(terminal.cwd))
			parts.append(computer.name)
			if let command = terminal.command { parts.append(command) }
		} else {
			parts.append(computer.name)
		}
		if case .away = computer.condition { parts.append("away") } else if computer.condition == .reconnecting { parts.append("connecting") }
		return parts.joined(separator: " · ")
	}

	func stop() {
		guard let session, let computer else { return }
		Task { try? await computer.remote.interrupt(session.pid) }
	}
}

/// A session's facts that fit a toolbar: its agents, the context it uses, what it cost. A click shows them all.
private struct SessionFacts: View {
	let row: HubSession
	let open: () -> Void

	var body: some View {
		Button(action: open) {
			HStack(spacing: 10) {
				if row.runningAgents > 0 { Label("\(row.runningAgents)", systemImage: "person.2.fill") }
				if let context = row.contextPercent { Label("\(context)%", systemImage: "gauge.with.dots.needle.50percent") }
				if let cost = row.cost, cost > 0 { Text(cost, format: .currency(code: "USD").precision(.fractionLength(2))) }
			}
			.font(.system(size: 12).monospacedDigit())
			.labelStyle(.titleAndIcon)
		}
		.help(help)
	}

	private var help: String {
		var parts: [String] = []
		if row.runningAgents > 0 { parts.append("\(row.runningAgents) agents working") }
		if let context = row.contextPercent { parts.append("\(context)% of the context used") }
		return (parts + ["the session's facts (⌥⌘I)"]).joined(separator: ", ")
	}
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

		/// The row of the sidebar under the pointer.
		private func row(at event: NSEvent) -> Item? {
			guard let workspace, let content = event.window?.contentView else { return nil }
			var point = content.convert(event.locationInWindow, from: nil)
			if !content.isFlipped { point.y = content.bounds.height - point.y }
			return workspace.rows.first { $0.value.contains(point) }?.key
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
				if event.scrollingDeltaX < 0, let workspace, let row = row(at: event) {
					event.trackSwipeEvent(options: [.lockDirection, .clampGestureAmount], dampenAmountThresholdMin: -1, max: 0) { [weak workspace] amount, phase, isComplete, _ in
						MainActor.assumeIsolated {
							guard let workspace else { return }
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
