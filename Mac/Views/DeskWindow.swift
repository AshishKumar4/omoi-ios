import OmpKit
import SwiftUI

/// One window: the sidebar, the parts beside it, and what opens over them.
struct DeskWindow: View {
	let desk: Desk
	@State private var workspace: Workspace
	@State private var bar = WindowFacts()
	/// What this window showed, for when the app starts again.
	@SceneStorage("workspace") private var saved: Data?
	@State private var hasRestored = false
	/// What the window shows below its toolbar: a sheet is sized from it.
	@State private var content = CGSize(width: 1280, height: 780)
	@Environment(\.accessibilityReduceMotion) private var still

	init(desk: Desk = .shared, workspace: Workspace = Workspace()) {
		self.desk = desk
		_workspace = State(initialValue: workspace)
	}

	var body: some View {
		if desk.computers.isEmpty { FirstStart(desk: desk).frame(minWidth: 640, minHeight: 420).ignoresSafeArea() } else { withComputers }
	}

	private var withComputers: some View {
		let sidebar = workspace.sidebar(in: content.width)
		return HStack(spacing: 0) {
			if sidebar != .hidden {
				Sidebar(desk: desk, workspace: workspace, isSlim: sidebar == .slim)
					.frame(width: sidebar == .slim ? 58 : workspace.sidebarWidth)
					.overlay(alignment: .trailing) { if sidebar == .full { SidebarEdge(workspace: workspace) } }
					.transition(still ? .identity : .move(edge: .leading))
			}
			Parts(desk: desk, workspace: workspace)
				.overlay(alignment: .topTrailing) { Replies(desk: desk, workspace: workspace) }
				.inspector(isPresented: Binding(get: { workspace.inspects }, set: { workspace.inspects = $0 })) {
					SessionInspector(desk: desk, workspace: workspace)
				}
		}
		.animation(still ? nil : .smooth(duration: 0.2), value: sidebar)
		.onChange(of: sidebar == .hidden ? 0 : sidebar == .slim ? 58 : workspace.sidebarWidth, initial: true) { _, width in bar.starts(parts: width) }
		.background(Color.card)
		.frame(minWidth: 640, minHeight: 420)
		.onGeometryChange(for: CGSize.self) { $0.size } action: {
			content = $0
			bar.fit($0.width)
		}
		.overlay {
			if workspace.isFinding {
				// A click beside the palette closes it, as Esc does.
				Color.black.opacity(0.001).onTapGesture { workspace.isFinding = false }
				Palette(desk: desk, workspace: workspace).padding(.top, 24).frame(maxHeight: .infinity, alignment: .top)
			} else if let creating = workspace.creating {
				Color.black.opacity(0.001).onTapGesture { workspace.creating = nil }
				NewPanel(desk: desk, workspace: workspace, asked: creating).id(creating).padding(.top, 24).frame(maxHeight: .infinity, alignment: .top)
			}
		}
		.sheet(item: Binding(get: { workspace.asking }, set: { workspace.asking = $0 })) { asking in
			let size = SheetSize.of(SheetSize.wanted(asking), in: content)
			Asked(asking: asking, desk: desk, workspace: workspace).frame(width: size.width, height: size.height)
		}
		.overlay(alignment: .bottom) { ClosingBar(closing: desk.closing) }
		// Said here: the terminal it was typed in is left.
		.onChange(of: desk.computers.map(\.remote.typingLost)) { before, _ in
			for computer in desk.computers {
				if let lost = computer.remote.typingLost, !before.contains(lost) { desk.closing.problem = computer.remote.sentence(lost) }
			}
		}
		.toolbar { DeskToolbar(desk: desk, workspace: workspace, bar: bar) }
		.background { NavigationInput(workspace: workspace) }
		.focusedSceneValue(\.workspace, workspace)
		.background { BarTeller(desk: desk, workspace: workspace, bar: bar) }
		.onAppear(perform: restore)
		.onChange(of: desk.asked, initial: true) { _, asked in
			guard let asked else { return }
			desk.asked = nil
			workspace.open(asked)
		}
		.background { Saving(workspace: workspace) { if hasRestored { saved = $0 } } }
	}

	private func restore() {
		defer { hasRestored = true }
		guard !hasRestored, let saved, let kept = try? JSONDecoder().decode(Workspace.Saved.self, from: saved) else { return }
		workspace.restore(kept)
	}
}

/// Tells what the window shows, for the next start, whenever that changes. A view of its own: the window is not made
/// anew for it with every switch.
private struct Saving: View {
	let workspace: Workspace
	let keep: (Data?) -> Void

	var body: some View { Color.clear.onChange(of: try? JSONEncoder().encode(workspace.saved)) { _, data in keep(data) } }
}

/// The answers of every computer as they come, at the top of what stands beside the sidebar.
private struct Replies: View {
	let desk: Desk
	let workspace: Workspace

	var body: some View {
		ReplyBanner(remotes: desk.computers.map(\.remote)) { remote, session in
			workspace.parts.contains { part in
				// One part alone hides the others.
				guard workspace.zoomed == nil || workspace.zoomed == part.id else { return false }
				guard let item = workspace.showing(part).item, item.agent == nil, let computer = desk.computer(item.computer) else { return false }
				return computer.remote === remote && computer.session(for: item)?.pid == session.pid
			}
		} open: { remote, session in
			guard let computer = desk.computers.first(where: { $0.remote === remote }) else { return }
			workspace.open(.session(computer: computer.id, conversation: session.sessionId, pid: session.pid))
		}
		.frame(maxWidth: 360)
		.padding(12)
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

/// How large a sheet is: the size it wants, but never more than its window has room for. A sheet is exactly as large as
/// it is made: macOS cuts off what is larger than it at both sides, and a frame with only a least size leaves the sheet
/// at that least size, also in a large window.
enum SheetSize {
	static let controls = CGSize(width: 620, height: 760)
	static let changes = CGSize(width: 980, height: 820)
	static let todos = CGSize(width: 560, height: 660)
	static let usage = CGSize(width: 720, height: 760)
	static let addComputer = CGSize(width: 640, height: 600)

	static func wanted(_ asking: Workspace.Asking) -> CGSize {
		switch asking {
		case .controls, .model: controls
		case .changes: changes
		case .todos: todos
		case .usage: usage
		case .addComputer: addComputer
		}
	}

	/// In a window that shows `content` below its toolbar: a margin is left at the sides and below.
	static func of(_ wanted: CGSize, in content: CGSize) -> CGSize {
		CGSize(width: min(wanted.width, content.width - 80), height: min(wanted.height, content.height - 60))
	}
}

/// What a sheet of the window asks for.
private struct Asked: View {
	let asking: Workspace.Asking
	let desk: Desk
	let workspace: Workspace

	var body: some View {
		switch asking {
		case .controls(let id, let pid):
			if let computer = desk.computer(id) { ControlsSheet(remote: computer.remote, session: computer.remote.session(pid)) { open($0, on: id) } }
		case .model(let id, let pid):
			if let computer = desk.computer(id) { ControlsSheet(remote: computer.remote, session: computer.remote.session(pid), picksModel: true) { open($0, on: id) } }
		case .changes(let id, let pid):
			if let computer = desk.computer(id) { ChangesSheet(session: computer.remote.session(pid)) }
		case .todos(let id, let pid):
			if let computer = desk.computer(id) { TodosSheet(session: computer.remote.session(pid)) }
		case .usage(let id):
			if let computer = desk.computer(id) { UsageSheet(computer: computer) }
		case .addComputer:
			FirstStart(desk: desk) { workspace.asking = nil }
		}
	}

	private func open(_ session: HubSession, on computer: String) {
		workspace.open(.session(computer: computer, conversation: session.sessionId, pid: session.pid))
	}
}

extension FocusedValues {
	@Entry var workspace: Workspace?
}

/// At the bottom of the window while something closed can be undone: "Closed logs. Undo". The end goes to the computer
/// only when it leaves.
private struct ClosingBar: View {
	let closing: Closing

	var body: some View {
		VStack(spacing: 6) {
			ForEach(closing.pending) { closed in
				HStack(spacing: 12) {
					Text(sentence(closed)).font(.system(size: 13))
					// ⌘Z is Edit > Undo, which undoes this too; a key here would take it from a text field.
					Button("Undo") { closing.undo(closed.id) }.buttonStyle(.borderless).fontWeight(.semibold).help("Undo (⌘Z)")
				}
				.padding(.horizontal, 16)
				.frame(height: 36)
				.glassEffect(.regular, in: .capsule)
				.transition(.move(edge: .bottom).combined(with: .opacity))
			}
			if let problem = closing.problem {
				HStack(spacing: 12) {
					Text(problem).font(.system(size: 13)).foregroundStyle(Color.bad).lineLimit(2)
					Button("OK") { closing.problem = nil }.buttonStyle(.borderless)
				}
				.padding(.horizontal, 16)
				.frame(minHeight: 36)
				.glassEffect(.regular, in: .capsule)
			}
		}
		.padding(.bottom, 18)
		.animation(.smooth(duration: 0.25), value: closing.pending.map(\.id))
	}

	private func sentence(_ closed: Closing.Pending) -> String {
		let verb = if case .session = closed.what { "Ended" } else { "Closed" }
		guard closed.wasBusy else { return "\(verb) \(closed.name)." }
		return if case .session = closed.what { "\(verb) \(closed.name), it was working." } else { "\(verb) \(closed.name), a program ran in it." }
	}
}
