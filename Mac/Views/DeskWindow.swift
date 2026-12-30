import OmpKit
import SwiftUI

/// One window: the sidebar, the parts beside it, and what opens over them.
struct DeskWindow: View {
	let desk: Desk
	@State private var workspace: Workspace
	/// What this window showed, for when the app starts again.
	@SceneStorage("workspace") private var saved: Data?
	@State private var hasRestored = false
	@Environment(\.accessibilityReduceMotion) private var still

	init(desk: Desk = .shared, workspace: Workspace = Workspace()) {
		self.desk = desk
		_workspace = State(initialValue: workspace)
	}

	var body: some View {
		if desk.computers.isEmpty { FirstStart(desk: desk).frame(minWidth: 640, minHeight: 420).ignoresSafeArea() } else { withComputers }
	}

	private var withComputers: some View {
		HStack(spacing: 0) {
			if workspace.sidebar != .hidden {
				Sidebar(desk: desk, workspace: workspace)
					.frame(width: workspace.sidebar == .slim ? 58 : workspace.sidebarWidth)
					.overlay(alignment: .trailing) { if workspace.sidebar == .full { SidebarEdge(workspace: workspace) } }
					.transition(still ? .identity : .move(edge: .leading))
			}
			Parts(desk: desk, workspace: workspace)
		}
		.animation(still ? nil : .smooth(duration: 0.2), value: workspace.sidebar)
		.background(Color.card)
		.ignoresSafeArea()
		.frame(minWidth: 640, minHeight: 420)
		.overlay(alignment: .top) {
			if workspace.isFinding { Palette(desk: desk, workspace: workspace).padding(.top, 70) }
		}
		.sheet(item: Binding(get: { workspace.asking }, set: { workspace.asking = $0 })) { asking in
			Asked(asking: asking, desk: desk, workspace: workspace).frame(minWidth: 520, minHeight: 460)
		}
		.focusedSceneValue(\.workspace, workspace)
		.navigationTitle(title)
		.onAppear(perform: restore)
		.onChange(of: try? JSONEncoder().encode(workspace.saved)) { _, data in if hasRestored { saved = data } }
	}

	/// What the system calls the window, in its menu and in Mission Control.
	private var title: String {
		guard let item = workspace.focused?.item, let computer = desk.computer(item.computer) else { return "Omoi" }
		return computer.session(for: item)?.label.name ?? computer.terminal(for: item)?.title ?? "Omoi"
	}

	private func restore() {
		defer { hasRestored = true }
		guard !hasRestored, let saved, let kept = try? JSONDecoder().decode(Workspace.Saved.self, from: saved) else { return }
		workspace.restore(kept)
	}
}

/// The edge of the sidebar, to make it wider or narrower.
private struct SidebarEdge: View {
	let workspace: Workspace
	@State private var start: Double?

	var body: some View {
		Color.clear
			.frame(width: 6)
			.contentShape(.rect)
			.pointerStyle(.columnResize)
			.gesture(
				DragGesture(minimumDistance: 1, coordinateSpace: .global)
					.onChanged { drag in
						let from = start ?? workspace.sidebarWidth
						start = from
						workspace.sidebarWidth = min(max(from + drag.translation.width, 200), 440)
					}
					.onEnded { _ in start = nil }
			)
			.accessibilityHidden(true)
	}
}

/// What a sheet of the window asks for.
private struct Asked: View {
	let asking: Workspace.Asking
	let desk: Desk
	let workspace: Workspace

	var body: some View {
		switch asking {
		case .newSession(let id):
			if let computer = desk.computer(id) {
				// It opens where it was asked for, if that part still shows what it showed then.
				NewSessionSheet(remote: computer.remote) { [part = workspace.focus, shown = workspace.focused?.item] pid in
					// Not for a computer removed meanwhile.
					guard desk.computer(id) === computer else { return }
					workspace.open(.session(computer: id, conversation: computer.remote.sessions.first { $0.pid == pid }?.sessionId, pid: pid), in: part, replacing: shown)
				}
			}
		case .newTerminal(let id):
			if let computer = desk.computer(id) {
				NewTerminalSheet(computer: computer) { [part = workspace.focus, shown = workspace.focused?.item] terminal in
					guard desk.computer(id) === computer else { return }
					workspace.open(.terminal(computer: id, id: terminal.id), in: part, replacing: shown)
				}
			}
		case .controls(let id, let pid):
			if let computer = desk.computer(id) { ControlsSheet(remote: computer.remote, session: computer.remote.session(pid)) }
		case .changes(let id, let pid):
			if let computer = desk.computer(id) { ChangesSheet(session: computer.remote.session(pid)) }
		case .todos(let id, let pid):
			if let computer = desk.computer(id) { TodosSheet(session: computer.remote.session(pid)) }
		case .agents(let id, let pid, let first):
			if let computer = desk.computer(id) { AgentsSheet(computer: id, session: computer.remote.session(pid), first: first) }
		case .usage(let id):
			if let computer = desk.computer(id) { UsageSheet(computer: computer) }
		}
	}
}

extension FocusedValues {
	@Entry var workspace: Workspace?
}
