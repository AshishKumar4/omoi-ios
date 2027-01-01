import OmpKit
import SwiftUI

/// The parts beside the sidebar, as the layout shares the room: side by side, one under another, or one alone.
struct Parts: View {
	let desk: Desk
	let workspace: Workspace

	var body: some View {
		if let zoomed = workspace.zoomed, let part = workspace.parts.first(where: { $0.id == zoomed }) {
			PartPane(part: part, desk: desk, workspace: workspace)
		} else {
			LayoutView(layout: workspace.layout, path: [], desk: desk, workspace: workspace)
		}
	}
}

private struct LayoutView: View {
	let layout: Arrangement
	/// Which way from the top: false is the first of a split, true the second.
	let path: [Bool]
	let desk: Desk
	let workspace: Workspace

	/// Between two parts: the ground of the sidebar, and room for the hand to take the edge.
	static let gap: CGFloat = 9

	var body: some View {
		switch layout {
		case .part(let part): PartPane(part: part, desk: desk, workspace: workspace)
		case .split(let axis, let first, let second, let share):
			GeometryReader { space in
				let across = axis == .across
				let room = (across ? space.size.width : space.size.height) - Self.gap
				let one = max(0, room * share)
				let stack = across
					? AnyLayout(HStackLayout(spacing: 0))
					: AnyLayout(VStackLayout(spacing: 0))
				stack {
					LayoutView(layout: first, path: path + [false], desk: desk, workspace: workspace)
						.frame(width: across ? one : nil, height: across ? nil : one)
					Edge(axis: axis, current: one) { place in workspace.setShare(path, place / room) } equal: { workspace.setShare(path, 0.5) }
						.frame(width: across ? Self.gap : nil, height: across ? nil : Self.gap)
					LayoutView(layout: second, path: path + [true], desk: desk, workspace: workspace)
				}
			}
		}
	}
}

/// The edge between two parts; dragging it gives one more room and the other less.
private struct Edge: View {
	let axis: Arrangement.Axis
	/// Where it is now, from the start of the first part.
	let current: CGFloat
	let move: (CGFloat) -> Void
	/// Two clicks on it make both parts equal.
	let equal: () -> Void
	@State private var start: CGFloat?
	@State private var isHovered = false

	var body: some View {
		Color.card
			.overlay { if isHovered { Capsule().fill(Color.accent.opacity(0.5)).frame(width: axis == .across ? 3 : 36, height: axis == .across ? 36 : 3) } }
			.contentShape(.rect)
			.onHover { isHovered = $0 }
			.pointerStyle(axis == .across ? .columnResize : .rowResize)
			.onTapGesture(count: 2, perform: equal)
			.help("Drag to share the room; click twice to make both equal")
			.gesture(
				DragGesture(minimumDistance: 1, coordinateSpace: .global)
					.onChanged { drag in
						let from = start ?? current
						start = from
						move(from + (axis == .across ? drag.translation.width : drag.translation.height))
					}
					.onEnded { _ in start = nil }
			)
			.accessibilityHidden(true)
	}
}

/// One part: a conversation, a terminal, or what to open there.
struct PartPane: View {
	let part: Part
	let desk: Desk
	let workspace: Workspace

	private var isFocused: Bool { workspace.focus == part.id }
	/// Restored at launch and not gone into since: its terminal only looks.
	private var isRestored: Bool { workspace.restored.contains(part.id) }
	/// What the sidebar's keys look at shows here, in the part with the keyboard, without being opened.
	private var preview: Item? { isFocused ? workspace.preview : nil }
	private var item: Item? { workspace.showing(part).item }
	private var computer: Computer? { item.flatMap { desk.computer($0.computer) } }

	private var hasHeader: Bool { workspace.parts.count > 1 && workspace.zoomed == nil }

	var body: some View {
		VStack(spacing: 0) {
			if hasHeader { PartHeader(part: part, name: name, desk: desk, workspace: workspace) }
			content.frame(maxWidth: .infinity, maxHeight: .infinity)
		}
			// Alone, a part has no header: the toolbar says what it shows.
			.frame(maxWidth: .infinity, maxHeight: .infinity)
			.background(Color.page)
			// With several parts, the one with the keyboard has an edge in its color.
			.overlay {
				if isFocused, workspace.parts.count > 1, workspace.zoomed == nil {
					Rectangle().strokeBorder(Color.own(name ?? "").opacity(0.55), lineWidth: 1.5).allowsHitTesting(false)
				}
			}
			// Whatever takes the keyboard in a part makes it the part with the keyboard: one fact for the menus and the keys.
			.environment(\.takesKeyboard, PartKeyboard { workspace.enter(part.id) })
			.environment(\.keyboardAsked, isFocused ? workspace.keyboardAsked : 0)
			.modifier(PartInput(part: part.id, workspace: workspace))
			// A sidebar row or a part dropped on an edge opens beside it there; in the middle, here.
			.modifier(EdgeDrop(part: part.id, desk: desk, workspace: workspace))
			.accessibilityElement(children: .contain)
			.accessibilityLabel(name ?? "Empty part")
	}

	private var name: String? {
		guard let item, let computer else { return nil }
		return item.agent ?? computer.session(for: item)?.label.name ?? computer.terminal(for: item)?.title ?? item.path.map { fileNameOf(path: $0) }
	}

	/// The terminal the session it shows runs in, where that shows instead of its conversation.
	private var sessionTerminal: (terminal: Terminal, pane: Terminal.Pane)? {
		guard part.showsTerminal, preview == nil, let item, case .session = item, let computer, let session = computer.session(for: item) else { return nil }
		return computer.terminal(of: session)
	}

	private var conversation: (computer: Computer, pid: Int)? {
		guard let item, case .session = item, sessionTerminal == nil, let computer, let session = computer.session(for: item) else { return nil }
		return (computer, session.pid)
	}

	private var content: some View {
		ZStack {
			// Always there, also while something else shows: it keeps the conversations that showed last.
			Conversations(shown: conversation, part: part.id, workspace: workspace, isFocused: isFocused, keyboardAsked: isFocused ? workspace.keyboardAsked : 0)
				// They tell this part what they draw: parts that change places take none of another's.
				.id(part.id)
			if conversation == nil { others }
		}
	}

	/// What shows here besides conversations.
	@ViewBuilder private var others: some View {
		if let item, let computer {
			switch item {
			case .session:
				if let session = computer.session(for: item), let (terminal, pane) = sessionTerminal {
					OpenSession(computer: computer, pid: session.pid, part: part.id, workspace: workspace) {
						TerminalPane(computer: computer, terminal: terminal, pane: terminal.panes.first { $0.named == part.pane } ?? pane, desk: desk, workspace: workspace, part: part.id, isFocused: isFocused, looks: isRestored, draws: false)
							// Ids are only unique within one computer: what a view holds belongs to its computer.
							.id("\(computer.id)/\(terminal.id)/\(isRestored)")
							.overlay(alignment: .top) { if isRestored { Restored() } }
					}
					.id("\(computer.id)/\(session.pid)")
				} else {
					Gone(computer: computer, what: "This session is not running any more.", canGoBack: workspace.canGoBack(in: part.id)) { leave(item) }
				}
			case .agent(_, _, _, let agent):
				if let session = computer.session(for: item) {
					AgentPane(computer: computer, pid: session.pid, agent: agent).id("\(computer.id)/\(session.pid)/\(agent)")
				} else {
					Gone(computer: computer, what: "The session of \(agent) is not running any more.", canGoBack: workspace.canGoBack(in: part.id)) { leave(item) }
				}
			case .terminal:
				// The pane the user chose here, while it runs the same process; else tmux's active one.
				if let terminal = computer.terminal(for: item), let pane = terminal.panes.first(where: { $0.named == part.pane }) ?? terminal.activePane {
					TerminalPane(computer: computer, terminal: terminal, pane: pane, desk: desk, workspace: workspace, part: part.id, isFocused: isFocused, looks: preview != nil || isRestored, draws: true)
						.id("\(computer.id)/\(terminal.id)/\(preview != nil || isRestored)")
						.overlay(alignment: .top) { if isRestored, preview == nil { Restored() } }
				} else if computer.remote.isCurrent {
					Gone(computer: computer, what: "This terminal is closed.", canGoBack: workspace.canGoBack(in: part.id)) { leave(item) }
				} else {
					Gone(computer: computer, what: "\(computer.name) is away. The terminal shows again once it is back.", canGoBack: workspace.canGoBack(in: part.id)) { leave(item) }
				}
			case .file(_, let path, let lines):
				// Another file, or other lines of it, is read anew and scrolled there.
				FilePane(computer: computer, path: path, lines: lines, part: part.id, workspace: workspace).id("\(computer.id)/\(path)/\(lines.map { "\($0.lowerBound)-\($0.upperBound)" } ?? "")")
			case .folder(_, let path):
				FolderPane(computer: computer, path: path, part: part.id, workspace: workspace).id("\(computer.id)/\(path)")
			}
		} else {
			Nothing(desk: desk, workspace: workspace)
		}
	}

	/// What showed here is gone: back to what showed before, or nothing.
	private func leave(_ item: Item) {
		if workspace.canGoBack(in: part.id) { workspace.back(in: part.id) } else { workspace.forget(item) }
	}
}

/// What the mouse does in a part, wherever its content has nothing of its own there: a click gives it the keyboard, the
/// right button offers its menu.
struct PartInput: ViewModifier {
	let part: UUID
	let workspace: Workspace

	func body(content: Content) -> some View {
		content
			.simultaneousGesture(
				TapGesture().onEnded { workspace.click(in: part) })
			.contextMenu {
				Button("Back") { workspace.back(in: part) }.disabled(!workspace.canGoBack(in: part))
				Divider()
				Button("Split Right") {
					workspace.enter(part)
					workspace.split(.across)
				}
				Button("Split Down") {
					workspace.enter(part)
					workspace.split(.down)
				}
				Button(workspace.zoomed == nil ? "Only This Part" : "All Parts") {
					workspace.enter(part)
					workspace.toggleZoom()
				}
				.disabled(workspace.parts.count < 2)
				Divider()
				Button("Close Part") {
					workspace.enter(part)
					_ = workspace.closePart()
				}
				.disabled(workspace.parts.count < 2)
			}
	}
}

/// The slim head of a part: what it shows, and the ways to split it, show it alone and take it off the screen. It is
/// also the handle to move the part, to another place or another window.
private struct PartHeader: View {
	let part: Part
	let name: String?
	let desk: Desk
	let workspace: Workspace

	var body: some View {
		HStack(spacing: 6) {
			if let name {
				SessionSign(label: OmpKit.Title(nil, name: name, folder: name), size: 16)
				// The name first: the buttons give way to it in a narrow part, and are in its right-click menu all the same.
				Text(name).font(.system(size: 12, weight: .medium)).foregroundStyle(workspace.focus == part.id ? Color.ink : .quiet).lineLimit(1).layoutPriority(1)
			} else {
				Text("Empty").font(.system(size: 12)).foregroundStyle(Color.faint)
			}
			Spacer(minLength: 8)
			ViewThatFits(in: .horizontal) {
				HStack(spacing: 0) {
					button("Split Right", "rectangle.split.2x1", "Split to the right (⌘D)") { workspace.split(.across) }
					button("Split Down", "rectangle.split.1x2", "Split down (⇧⌘D)") { workspace.split(.down) }
					zoom
					close
				}
				close
				Color.clear.frame(width: 0)
			}
		}
		.padding(.horizontal, 10)
		.frame(height: 28)
		.background(Color.card.opacity(0.6))
		.overlay(alignment: .bottom) { Rectangle().fill(Color.hair).frame(height: 0.5) }
		.contentShape(.rect)
		// Moved by its head, to another place of this window or of another.
		.onDrag {
			let token = "\(name ?? "Part") (Omoi \(UUID().uuidString))"
			// What it shows, a preview too: a part leaves its place only while it shows its own.
			desk.dragged = Dragged(token: token, visit: workspace.showing(part), part: (workspace, part.id))
			return NSItemProvider(object: token as NSString)
		}
		.help(name.map { "\($0). Drag to move this part." } ?? "")
	}

	private var zoom: some View {
		button(
			workspace.zoomed == nil ? "Only This Part" : "All Parts", workspace.zoomed == nil ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left",
			workspace.zoomed == nil ? "Only this part (⇧⌘↩)" : "All parts again (⇧⌘↩)"
		) { workspace.toggleZoom() }
		.disabled(workspace.parts.count < 2)
	}

	private var close: some View {
		button("Close Part", "xmark", "Close this part (⌘W). What it shows goes on running; close that in the sidebar.") { _ = workspace.closePart() }
			.disabled(workspace.parts.count < 2)
	}

	private func button(_ title: String, _ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
		Button {
			workspace.enter(part.id)
			action()
		} label: {
			Image(systemName: symbol).font(.system(size: 11.5, weight: .medium)).frame(width: 22, height: 20).contentShape(.rect)
		}
		.buttonStyle(.plain)
		.foregroundStyle(Color.quiet)
		.help(help)
		.accessibilityLabel(title)
	}
}

/// Where a dragged sidebar row or part lands on a part: an edge splits there and shows it in the new half, the middle
/// shows it here. A part that moves leaves its old place. Other drags, such as a picture for the message field, pass by.
private struct EdgeDrop: ViewModifier {
	let part: UUID
	let desk: Desk
	let workspace: Workspace
	@State private var side: Workspace.Side??
	@State private var size = CGSize.zero

	func body(content: Content) -> some View {
		content
			.onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
			.onDrop(of: [.plainText], delegate: Delegate(size: size, desk: desk, side: $side) { dragged, side in
				if let moving = dragged.part {
					workspace.move(dragged.visit, from: moving, to: part, on: side)
				} else {
					workspace.place(dragged.visit, at: part, on: side)
				}
			})
			.overlay(alignment: alignment) {
				if let side {
					Rectangle().fill(Color.accent.opacity(0.16)).border(Color.accent.opacity(0.6), width: 1.5)
						.frame(width: side == .left || side == .right ? size.width / 2 : nil, height: side == .up || side == .down ? size.height / 2 : nil)
						.allowsHitTesting(false)
				}
			}
	}

	private var alignment: Alignment {
		switch side {
		case .left?: .leading
		case .right?: .trailing
		case .up?: .top
		case .down?: .bottom
		default: .center
		}
	}

	private struct Delegate: DropDelegate {
		let size: CGSize
		let desk: Desk
		@Binding var side: Workspace.Side??
		let drop: (Dragged, Workspace.Side?) -> Void

		func validateDrop(info _: DropInfo) -> Bool { MainActor.assumeIsolated { desk.dragged != nil } }

		func dropUpdated(info: DropInfo) -> DropProposal? {
			side = .some(Self.side(of: info.location, in: size))
			return DropProposal(operation: .move)
		}

		func dropExited(info _: DropInfo) { side = nil }

		func performDrop(info: DropInfo) -> Bool {
			side = nil
			let target = Self.side(of: info.location, in: size)
			guard let provider = info.itemProviders(for: [.plainText]).first else { return false }
			_ = provider.loadObject(ofClass: NSString.self) { text, _ in
				let text = text as? String
				Task { @MainActor in
					guard let dragged = desk.dragged, dragged.token == text else { return }
					desk.dragged = nil
					drop(dragged, target)
				}
			}
			return true
		}

		/// The edge it is nearest to, in the outer third; the middle is none.
		static func side(of point: CGPoint, in size: CGSize) -> Workspace.Side? {
			guard size.width > 0, size.height > 0 else { return nil }
			let (x, y) = (point.x / size.width, point.y / size.height)
			let edges: [(Workspace.Side, CGFloat)] = [(.left, x), (.right, 1 - x), (.up, y), (.down, 1 - y)]
			guard let nearest = edges.min(by: { $0.1 < $1.1 }), nearest.1 < 0.3 else { return nil }
			return nearest.0
		}
	}
}

/// A session whose terminal the part shows, held open while it shows. Its own `Session` tells the part what it draws:
/// that process with that conversation, which File > End Session ends.
private struct OpenSession<Content: View>: View {
	let computer: Computer
	let pid: Int
	let part: UUID
	let workspace: Workspace
	@ViewBuilder let content: Content
	@State private var session: Session?
	/// This view, among those the part has had.
	@State private var me = UUID()

	/// None while it has no conversation: the computer could only be told a process, which can run another by then.
	private var drawn: Closing.What? { session.flatMap { session in session.sessionId.map { .session(pid: session.pid, sessionId: $0) } } }

	var body: some View {
		content
			.background { ReadsReplies(remote: computer.remote, pid: pid, isShown: computer.remote.freshness.isLive) }
			.onAppear { session = computer.show(pid) }
			.onDisappear {
				if let session { computer.hide(session) }
				workspace.draws(nil, by: me, in: part, at: \.session)
			}
			.onChange(of: drawn, initial: true) { _, now in workspace.draws(now, by: me, in: part, at: \.session) }
	}
}

/// A terminal shown again at launch only looks: the window keeps the size another screen may have given it.
private struct Restored: View {
	var body: some View {
		Text("Click to type here")
			.font(.system(size: 11.5))
			.foregroundStyle(Color.quiet)
			.padding(.horizontal, 10)
			.frame(height: 24)
			.background(Color.card.opacity(0.9), in: .capsule)
			.padding(.top, 8)
			.allowsHitTesting(false)
	}
}

/// What was shown here is gone: Back leads to what showed before.
private struct Gone: View {
	let computer: Computer
	let what: String
	let canGoBack: Bool
	let leave: () -> Void

	var body: some View {
		VStack(spacing: 12) {
			Text(what).font(.system(size: 14)).foregroundStyle(Color.quiet).multilineTextAlignment(.center)
			Button(action: leave) { Label(canGoBack ? "Back" : "Close", systemImage: canGoBack ? "chevron.left" : "xmark") }
				.buttonStyle(.bordered)
				.help(canGoBack ? "Back (⌘[)" : "Show nothing here")
		}
		.padding(30)
	}
}

/// An empty part offers what can be opened in it: what needs the user and the newest work, and buttons for new ones.
private struct Nothing: View {
	let desk: Desk
	let workspace: Workspace

	var body: some View {
		let lineup = Lineup(workspace.computers(in: desk))
		let offered = Array(lineup.all.prefix(6))
		VStack(spacing: 18) {
			OmoiMark().opacity(0.9)
			if let away = desk.computers.first(where: { if case .away = $0.condition { true } else { false } }), desk.computers.count == 1, case .away(let reason) = away.condition {
				VStack(spacing: 8) {
					Text("\(away.name) is away").font(.system(size: 17, weight: .semibold))
					Text(reason ?? "It cannot be reached now.").font(.system(size: 13)).foregroundStyle(Color.quiet).multilineTextAlignment(.center).frame(maxWidth: 420)
					Button("Try Again") { Task { await away.retry() } }.buttonStyle(.bordered).padding(.top, 4)
				}
			} else {
				if !offered.isEmpty {
					VStack(alignment: .leading, spacing: 2) {
						ForEach(offered) { entry in
							Button { workspace.open(entry.item) } label: {
								EntryRow(entry: entry, place: .closed, showsComputer: entry.computer !== desk.computers.first).frame(width: 340)
							}
							.buttonStyle(.plain)
						}
					}
				}
				HStack(spacing: 10) {
					Button("New…") { workspace.startNew(in: desk) }.help("⌘N: a session or a terminal")
					Button("Go to…") { workspace.isFinding = true }.help("⌘K")
				}
				.controlSize(.large)
				.disabled(!desk.computers.contains { $0.remote.isCurrent })
			}
		}
		.padding(30)
	}
}

/// Tells the window that something in a part took the keyboard.
struct PartKeyboard {
	var took: @MainActor () -> Void = {}
	@MainActor func callAsFunction() { took() }
}

extension EnvironmentValues {
	@Entry var takesKeyboard = PartKeyboard()
	/// Changes each time the part with the keyboard is to take it back.
	@Entry var keyboardAsked = 0
}
