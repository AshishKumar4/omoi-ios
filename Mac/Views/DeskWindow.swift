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
		let focus = Focus(desk: desk, workspace: workspace)
		return HStack(spacing: 0) {
			if workspace.sidebar != .hidden {
				Sidebar(desk: desk, workspace: workspace)
					.frame(width: workspace.sidebar == .slim ? 58 : workspace.sidebarWidth)
					.overlay(alignment: .trailing) { if workspace.sidebar == .full { SidebarEdge(workspace: workspace) } }
					.transition(still ? .identity : .move(edge: .leading))
			}
			Parts(desk: desk, workspace: workspace)
				.inspector(isPresented: Binding(get: { workspace.inspects }, set: { workspace.inspects = $0 })) {
					SessionInspector(desk: desk, workspace: workspace)
				}
		}
		.animation(still ? nil : .smooth(duration: 0.2), value: workspace.sidebar)
		.background(Color.card)
		.frame(minWidth: 640, minHeight: 420)
		.overlay {
			if workspace.isFinding {
				// A click beside the palette closes it, as Esc does.
				Color.black.opacity(0.001).onTapGesture { workspace.isFinding = false }
				Palette(desk: desk, workspace: workspace).padding(.top, 24).frame(maxHeight: .infinity, alignment: .top)
			}
		}
		.sheet(item: Binding(get: { workspace.asking }, set: { workspace.asking = $0 })) { asking in
			Asked(asking: asking, desk: desk, workspace: workspace).frame(minWidth: 520, minHeight: 460)
		}
		.toolbar { DeskToolbar(desk: desk, workspace: workspace) }
		.background { NavigationInput(workspace: workspace) }
		.focusedSceneValue(\.workspace, workspace)
		.navigationTitle(focus.title)
		.navigationSubtitle(focus.subtitle)
		.onAppear(perform: restore)
		.onChange(of: try? JSONEncoder().encode(workspace.saved)) { _, data in if hasRestored { saved = data } }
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
		case .model(let id, let pid):
			if let computer = desk.computer(id) { ControlsSheet(remote: computer.remote, session: computer.remote.session(pid), picksModel: true) }
		case .changes(let id, let pid):
			if let computer = desk.computer(id) { ChangesSheet(session: computer.remote.session(pid)) }
		case .todos(let id, let pid):
			if let computer = desk.computer(id) { TodosSheet(session: computer.remote.session(pid)) }
		case .agents(let id, let pid, let first):
			if let computer = desk.computer(id) { AgentsSheet(computer: id, session: computer.remote.session(pid), first: first) }
		case .usage(let id):
			if let computer = desk.computer(id) { UsageSheet(computer: computer) }
		case .addComputer:
			FirstStart(desk: desk) { workspace.asking = nil }.frame(minWidth: 640, minHeight: 560)
		}
	}
}

extension FocusedValues {
	@Entry var workspace: Workspace?
}
