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
			.accessibilityElement(children: .contain)
			.accessibilityLabel(name ?? "Empty part")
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
					Gone(computer: computer, what: "This session is not running any more.") { workspace.forget(item) }
				}
			case .terminal:
				if let terminal = computer.terminal(for: item), let pane = terminal.activePane {
					TerminalPane(computer: computer, terminal: terminal, pane: pane, desk: desk, workspace: workspace, part: part.id, isFocused: isFocused, looks: preview != nil || isRestored)
						.id("\(computer.id)/\(terminal.id)/\(preview != nil || isRestored)")
						.overlay(alignment: .top) { if isRestored, preview == nil { Restored() } }
				} else if computer.remote.isCurrent {
					Gone(computer: computer, what: "This terminal is closed.") { workspace.forget(item) }
				} else {
					Gone(computer: computer, what: "\(computer.name) is away. The terminal shows again once it is back.", close: nil)
				}
			}
		} else {
			Nothing(desk: desk, workspace: workspace)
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

/// What was shown here is gone.
private struct Gone: View {
	let computer: Computer
	let what: String
	let close: (() -> Void)?

	var body: some View {
		VStack(spacing: 12) {
			Text(what).font(.system(size: 14)).foregroundStyle(Color.quiet).multilineTextAlignment(.center)
			if let close { Button("Close", action: close).buttonStyle(.bordered) }
		}
		.padding(30)
	}
}

/// An empty part says what can be opened in it, and how.
private struct Nothing: View {
	let desk: Desk
	let workspace: Workspace

	var body: some View {
		VStack(spacing: 18) {
			OmoiMark().opacity(0.9)
			if let away = desk.computers.first(where: { if case .away = $0.condition { true } else { false } }), desk.computers.count == 1, case .away(let reason) = away.condition {
				VStack(spacing: 8) {
					Text("\(away.name) is away").font(.system(size: 17, weight: .semibold))
					Text(reason ?? "It cannot be reached now.").font(.system(size: 13)).foregroundStyle(Color.quiet).multilineTextAlignment(.center).frame(maxWidth: 420)
					Button("Try again") { Task { await away.retry() } }.buttonStyle(.bordered).padding(.top, 4)
				}
			} else {
				Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 9) {
					hint("⌘K", "Find and go to anything")
					hint("⌘N", "New session")
					hint("⌘T", "New terminal")
					hint("⌘D", "Split to the right")
				}
			}
		}
		.padding(30)
	}

	private func hint(_ keys: String, _ text: String) -> some View {
		GridRow {
			Text(keys).font(.system(size: 12, weight: .semibold, design: .monospaced)).foregroundStyle(Color.accent).gridColumnAlignment(.trailing)
			Text(text).font(.system(size: 13)).foregroundStyle(Color.quiet)
		}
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
