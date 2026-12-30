import AppKit
import OmpKit
import SwiftUI

/// A terminal: every pane of its tmux window, laid out as tmux lays them out, each drawn from the screen the computer
/// keeps of it. Keys go to the pane with the keyboard; the user's tmux prefix works as in tmux.
struct TerminalPane: View {
	let computer: Computer
	let terminal: Terminal
	/// The pane that has the keyboard first: a session's own, or the window's active one.
	let pane: Terminal.Pane
	let desk: Desk
	let workspace: Workspace
	/// The part it is in: what a key starts opens there.
	let part: UUID
	let isFocused: Bool
	/// Only looked at: the window keeps its size.
	let looks: Bool
	@State private var control: TerminalControl
	@State private var host = TerminalHost.Model()
	@State private var finding: String?
	@Environment(\.takesKeyboard) private var takesKeyboard
	@Environment(\.keyboardAsked) private var keyboardAsked

	init(computer: Computer, terminal: Terminal, pane: Terminal.Pane, desk: Desk, workspace: Workspace, part: UUID, isFocused: Bool, looks: Bool) {
		(self.computer, self.terminal, self.pane, self.desk, self.workspace, self.part, self.isFocused, self.looks) = (computer, terminal, pane, desk, workspace, part, isFocused, looks)
		_control = State(initialValue: TerminalControl(remote: computer.remote))
	}

	private var keys: TmuxKeys { control.keys }

	var body: some View {
		TerminalHost(computer: computer, terminal: terminal, first: pane, isFocused: isFocused && !looks, sizes: !looks, state: host, size: 13 * Look.shared.size, asked: keyboardAsked) { input, screen in
			control.type(input, in: screen, panes: panes)
		}
		.background(Color.page)
		.overlay(alignment: .bottom) { if keys.showsKeys, let bindings = keys.bindings { KeyPanel(bindings: bindings, showsAll: keys.showsAll).padding(16) } }
		.overlay(alignment: .bottomLeading) { if let notice = keys.notice { Notice(text: notice) { keys.say(nil) }.padding(16) } }
		.overlay(alignment: .topTrailing) { if let finding { FindBar(text: finding, found: host.found) {
					self.finding = $0
					host.find($0)
				} close: {
					self.finding = nil
					host.find("")
				}.padding(12) } }
		.overlay { if let ended = host.ended { Ended(reason: ended) { host.reopen() } } }
		// Until the screen is here, the part says what it waits for; what is typed meanwhile is not sent, and the user hears it.
		.overlay(alignment: .top) { if !host.isShown, host.ended == nil { waiting } }
		.overlay(alignment: .top) { if host.onlyLooks, !looks { looking } }
		// Read again at each connection: the user can change them meanwhile.
		.task(id: [computer.remote.isCurrent ? "on" : "off", terminal.server ?? ""]) { await keys.load(for: terminal, from: computer.remote) }
		.onAppear {
			host.tookKeyboard = { if !looks { takesKeyboard() } }
			host.chose = { control.moved() }
			host.stepped = { control.shows($0) }
		}
		.onChange(of: isFocused) { if isFocused, !looks { host.takeSize() } }
		.onChange(of: workspace.findsInTerminal) { if isFocused { finding = finding ?? "" } }
		.onChange(of: host.refused) {
			keys.say(computer.remote.state != .online ? "Not sent: \(computer.name) is not reached now." : host.ended != nil ? "Not sent: the pane ended." : "Not sent: the terminal shows nothing yet.")
		}
		.asks(for: control)
		.accessibilityElement(children: .contain)
		.accessibilityLabel("Terminal \(terminal.title)")
	}

	private var waiting: some View {
		HStack(spacing: 8) {
			ProgressView().controlSize(.small)
			Text(computer.remote.isCurrent ? "Opening the terminal" : "\(computer.name) is away. The terminal goes on once it is back.")
		}
		.font(.system(size: 11.5))
		.foregroundStyle(Color.quiet)
		.padding(.horizontal, 10)
		.frame(height: 26)
		.background(Color.card.opacity(0.9), in: .capsule)
		.padding(.top, 8)
	}

	private var looking: some View {
		Text("Shown at the size of another screen. Click to give it this size.")
			.font(.system(size: 11.5))
			.foregroundStyle(Color.quiet)
			.padding(.horizontal, 10)
			.frame(height: 24)
			.background(Color.card.opacity(0.9), in: .capsule)
			.padding(.top, 8)
	}

	/// The panes of this window, for what is typed in them.
	private var panes: TerminalControl.Panes {
		TerminalControl.Panes(screen: { host.screen($0) }, focus: { host.focus($0) }, act: { act($0, on: $1) })
	}

	private func act(_ action: TmuxKeys.Action, on screen: Screen) {
		// What the part shows now, as a conversation shown as its terminal: another window takes its place only while it
		// shows that, of a computer that is still there.
		let shown = workspace.parts.first { $0.id == self.part }?.item
		let (part, computer, desk) = (part, computer, desk)
		control.act(action, on: screen, of: terminal) { [workspace] other in
			guard desk.computer(computer.id) === computer else { return }
			workspace.open(.terminal(computer: computer.id, id: other.id), in: part, replacing: shown)
		} own: { action in
			switch action {
			case .find: workspace.isFinding = true
			case .sidebar: workspace.askSidebar()
			case .zoomPane: host.zoom(screen.pane)
			case .copyMode: host.scrollMode(screen.pane)
			case .sendPrefix: if let prefix = keys.bindings?.prefix, !screen.send([.key(prefix)]) { host.refused += 1 }
			// One window only: the sidebar's order.
			case .nextWindow, .previousWindow: workspace.step(action == .nextWindow ? 1 : -1, in: Lineup(desk.computers).all)
			default: break
			}
		}
	}
}

/// The keys after the prefix: the user's own, and those of the app.
private struct KeyPanel: View {
	let bindings: Bindings
	let showsAll: Bool

	private static let usual = ["c", "%", "\"", "Left", "z", "x", ",", "n", "p", "0", "w", "[", "d", "o"]

	var body: some View {
		let shown = showsAll ? bindings.keys : Self.usual.compactMap { key in bindings.keys.first { $0.key == key } }
		VStack(alignment: .leading, spacing: 12) {
			HStack {
				Text(bindings.prefix).font(.system(size: 13, weight: .bold, design: .monospaced)).foregroundStyle(Color.accent)
				Text("your tmux keys").font(.system(size: 13)).foregroundStyle(Color.quiet)
				Spacer()
				if !showsAll { Text("? all of them").font(.system(size: 12)).foregroundStyle(Color.faint) }
			}
			ScrollView {
				LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 5) {
					ForEach(shown, id: \.key) { binding in
						HStack(spacing: 10) {
							Text(binding.key.replacing("Left", with: "←")).font(.system(size: 12.5, weight: .semibold, design: .monospaced)).frame(width: 46, alignment: .trailing)
							Text(TmuxKeys.words(for: binding.command)).font(.system(size: 12.5)).foregroundStyle(Color.quiet).lineLimit(1)
						}
					}
				}
			}
			.frame(maxHeight: showsAll ? 360 : nil)
			.fixedSize(horizontal: false, vertical: !showsAll)
		}
		.padding(18)
		.frame(width: 560)
		.background(Color.card, in: .rect(cornerRadius: 14, style: .continuous))
		.overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.hair, lineWidth: 0.8) }
		.shadow(color: .black.opacity(0.25), radius: 20, y: 8)
		.accessibilityElement(children: .contain)
		.accessibilityLabel("Your tmux keys")
	}
}

private struct Notice: View {
	let text: String
	let close: () -> Void

	var body: some View {
		HStack(spacing: 10) {
			Text(text).font(.system(size: 12.5))
			Button("Close", systemImage: "xmark", action: close).labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Color.faint)
		}
		.padding(.horizontal, 12)
		.frame(height: 30)
		.background(Color.card, in: .capsule)
		.task {
			try? await Task.sleep(for: .seconds(4))
			close()
		}
	}
}

private struct FindBar: View {
	let text: String
	let found: Int
	let change: (String) -> Void
	let close: () -> Void
	@FocusState private var hasKeyboard: Bool

	var body: some View {
		HStack(spacing: 8) {
			Image(systemName: "magnifyingglass").foregroundStyle(Color.faint)
			TextField("Find in the history", text: Binding(get: { text }, set: change)).textFieldStyle(.plain).frame(width: 200).focused($hasKeyboard)
				.onKeyPress(.escape) {
					close()
					return .handled
				}
			if !text.isEmpty { Text(found == 0 ? "none" : "\(found)").font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Color.faint) }
			Button("Close", systemImage: "xmark", action: close).labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Color.faint)
		}
		.font(.system(size: 13))
		.padding(.horizontal, 12)
		.frame(height: 32)
		.background(Color.card, in: .capsule)
		.overlay { Capsule().strokeBorder(Color.hair, lineWidth: 0.8) }
		.onAppear { hasKeyboard = true }
	}
}

private struct Ended: View {
	let reason: String
	let reopen: () -> Void

	var body: some View {
		VStack(spacing: 10) {
			Text(reason == "closed" ? "This pane is closed." : reason == "changed" ? "This pane runs something else now." : reason).font(.system(size: 14)).foregroundStyle(Color.quiet)
			if reason != "closed" { Button("Show it again", action: reopen).buttonStyle(.bordered) }
		}
		.padding(20)
		.background(Color.card, in: .rect(cornerRadius: 12))
	}
}
