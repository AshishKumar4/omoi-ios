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
	static let gap: CGFloat = 6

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
					Edge(axis: axis, current: one) { place in workspace.setShare(path, place / room) }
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
	@State private var start: CGFloat?

	var body: some View {
		Color.card
			.contentShape(.rect)
			.pointerStyle(axis == .across ? .columnResize : .rowResize)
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
	private var item: Item? { preview ?? part.item }
	private var computer: Computer? { item.flatMap { desk.computer($0.computer) } }

	var body: some View {
		content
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
			// A click on what the sidebar's keys look at opens it, and goes no further: it was not open when it came.
			.simultaneousGesture(TapGesture().onEnded { if let preview { workspace.open(preview) } else { workspace.enter(part.id) } })
			// A sidebar row dropped on an edge opens beside it there; in the middle, here.
			.modifier(EdgeDrop(part: part.id, workspace: workspace))
			.contextMenu { partMenu }
			.accessibilityElement(children: .contain)
			.accessibilityLabel(name ?? "Empty part")
	}

	/// What a part offers on the right mouse button, wherever its content has nothing of its own there.
	@ViewBuilder private var partMenu: some View {
		Button("Back") { workspace.back(in: part.id) }.disabled(!workspace.canGoBack(in: part.id))
		Divider()
		Button("Split Right") {
			workspace.enter(part.id)
			workspace.split(.across)
		}
		Button("Split Down") {
			workspace.enter(part.id)
			workspace.split(.down)
		}
		Button(workspace.zoomed == nil ? "Only This Part" : "All Parts") {
			workspace.enter(part.id)
			workspace.toggleZoom()
		}
		.disabled(workspace.parts.count < 2)
		Divider()
		Button("Close Part") {
			workspace.enter(part.id)
			_ = workspace.closePart()
		}
		.disabled(workspace.parts.count < 2)
	}

	private var name: String? {
		guard let item, let computer else { return nil }
		return computer.session(for: item)?.label.name ?? computer.terminal(for: item)?.title
	}

	@ViewBuilder private var content: some View {
		if let item, let computer {
			switch item {
			case .session:
				if let session = computer.session(for: item) {
					if part.showsTerminal, preview == nil, case let (terminal, pane)? = computer.terminal(of: session) {
						TerminalPane(computer: computer, terminal: terminal, pane: pane, desk: desk, workspace: workspace, part: part.id, isFocused: isFocused, looks: isRestored)
							// Ids are only unique within one computer: what a view holds belongs to its computer.
							.id("\(computer.id)/\(terminal.id)/\(isRestored)")
							.overlay(alignment: .top) { if isRestored { Restored() } }
					} else {
						OpenSession(computer: computer, pid: session.pid, workspace: workspace, isFocused: isFocused)
							.id("\(computer.id)/\(session.pid)")
					}
				} else {
					Gone(computer: computer, what: "This session is not running any more.", canGoBack: workspace.canGoBack(in: part.id)) { leave(item) }
				}
			case .terminal:
				if let terminal = computer.terminal(for: item), let pane = terminal.activePane {
					TerminalPane(computer: computer, terminal: terminal, pane: pane, desk: desk, workspace: workspace, part: part.id, isFocused: isFocused, looks: preview != nil || isRestored)
						.id("\(computer.id)/\(terminal.id)/\(preview != nil || isRestored)")
						.overlay(alignment: .top) { if isRestored, preview == nil { Restored() } }
				} else if computer.remote.isCurrent {
					Gone(computer: computer, what: "This terminal is closed.", canGoBack: workspace.canGoBack(in: part.id)) { leave(item) }
				} else {
					Gone(computer: computer, what: "\(computer.name) is away. The terminal shows again once it is back.", canGoBack: workspace.canGoBack(in: part.id)) { leave(item) }
				}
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

/// Where a dragged sidebar row lands on a part: an edge splits there, the middle shows it here. Other drags, such as a
/// picture for the message field, pass by.
private struct EdgeDrop: ViewModifier {
	let part: UUID
	let workspace: Workspace
	@State private var side: Workspace.Side??
	@State private var size = CGSize.zero

	func body(content: Content) -> some View {
		content
			.onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
			.onDrop(of: [.plainText], delegate: Delegate(size: size, workspace: workspace, side: $side) { item, side in
				if let side { workspace.open(item, beside: part, on: side) } else {
					workspace.enter(part)
					workspace.open(item)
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
		let workspace: Workspace
		@Binding var side: Workspace.Side??
		let drop: (Item, Workspace.Side?) -> Void

		func validateDrop(info _: DropInfo) -> Bool { MainActor.assumeIsolated { workspace.dragged != nil } }

		func dropUpdated(info: DropInfo) -> DropProposal? {
			side = .some(Self.side(of: info.location, in: size))
			return DropProposal(operation: .copy)
		}

		func dropExited(info _: DropInfo) { side = nil }

		func performDrop(info: DropInfo) -> Bool {
			side = nil
			let target = Self.side(of: info.location, in: size)
			guard let provider = info.itemProviders(for: [.plainText]).first else { return false }
			_ = provider.loadObject(ofClass: NSString.self) { text, _ in
				let text = text as? String
				Task { @MainActor in
					guard let dragged = workspace.dragged, dragged.token == text else { return }
					workspace.dragged = nil
					drop(dragged.item, target)
				}
			}
			return true
		}

		/// The edge it is nearest to, in the outer quarter; the middle is none.
		static func side(of point: CGPoint, in size: CGSize) -> Workspace.Side? {
			guard size.width > 0, size.height > 0 else { return nil }
			let (x, y) = (point.x / size.width, point.y / size.height)
			let edges: [(Workspace.Side, CGFloat)] = [(.left, x), (.right, 1 - x), (.up, y), (.down, 1 - y)]
			guard let nearest = edges.min(by: { $0.1 < $1.1 }), nearest.1 < 0.25 else { return nil }
			return nearest.0
		}
	}
}

/// Holds the session open while the part shows it, and lets it go after.
private struct OpenSession: View {
	let computer: Computer
	let pid: Int
	let workspace: Workspace
	let isFocused: Bool
	@State private var session: Session?

	var body: some View {
		Group {
			if let session { ConversationPane(computer: computer, session: session, workspace: workspace, isFocused: isFocused) } else { Color.page }
		}
		.onAppear { session = computer.show(pid) }
		.onDisappear { if let session { computer.hide(session) } }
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
		let lineup = Lineup(desk.computers)
		let offered = Array((lineup.needsYou + lineup.working + lineup.ready + lineup.terminals).prefix(6))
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
					Button("New Session…") { workspace.asking = .newSession(computer: workspace.focusedComputer(in: desk)) }.help("⌘N")
					Button("New Terminal…") { workspace.asking = .newTerminal(computer: workspace.focusedComputer(in: desk)) }.help("⌘T")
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
