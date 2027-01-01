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
	/// The part is the terminal's: its window and panes are what File > Close Terminal ends. A session's terminal is not.
	let draws: Bool
	@State private var control: TerminalControl
	@State private var host = TerminalHost.Model()
	@State private var finding: String?
	/// This view, among those the part has had.
	@State private var me = UUID()
	@Environment(\.takesKeyboard) private var takesKeyboard
	@Environment(\.keyboardAsked) private var keyboardAsked

	init(computer: Computer, terminal: Terminal, pane: Terminal.Pane, desk: Desk, workspace: Workspace, part: UUID, isFocused: Bool, looks: Bool, draws: Bool) {
		(self.computer, self.terminal, self.pane, self.desk, self.workspace, self.part, self.isFocused, self.looks, self.draws) = (computer, terminal, pane, desk, workspace, part, isFocused, looks, draws)
		_control = State(initialValue: TerminalControl(remote: computer.remote))
	}

	private var keys: TmuxKeys { control.keys }

	/// The window and the panes its screens draw, as they draw them.
	private var drawn: Closing.What? { host.drawn.isEmpty ? nil : .terminal(id: terminal.id, panes: host.drawn) }

	var body: some View {
		TerminalHost(computer: computer, terminal: terminal, first: pane, isFocused: isFocused && !looks, sizes: !looks, state: host, size: 13 * Look.shared.size, asked: keyboardAsked) { input, screen in
			control.type(input, in: screen, act: { act($0, on: $1) })
		}
		.background(Color.page)
		// After the prefix: why the user's tmux keys do nothing here yet.
		.overlay(alignment: .bottom) { if keys.showsKeys { keysWait } }
		.overlay(alignment: .bottomLeading) { if let notice = keys.notice { Notice(text: notice) { keys.say(nil) }.padding(16) } }
		.overlay(alignment: .topTrailing) { if let finding { FindBar(text: finding, found: host.found) {
					self.finding = $0
					host.find($0)
				} close: {
					self.finding = nil
					host.find("")
				}.padding(12) } }
		.overlay { if let ended = host.ended { Ended(reason: ended) { host.reopen() } } }
		// Until the screen is here, the part says what it waits for; what is typed meanwhile goes once it is.
		.overlay(alignment: .top) { if !host.isShown, host.ended == nil { waiting } }
		.overlay(alignment: .top) { if host.onlyLooks, !looks { looking } }
		// Read again at each connection: the user can change them meanwhile.
		.task(id: [computer.remote.isCurrent ? "on" : "off", terminal.server ?? ""]) { await keys.load(for: terminal, from: computer.remote) }
		.onAppear {
			host.tookKeyboard = { if !looks { takesKeyboard() } }
			// Its own click: SwiftUI's gesture around it does not hear of one an AppKit view takes.
			host.wokeByClick = { workspace.click(in: part) }
		}
		.onChange(of: isFocused) { if isFocused, !looks { host.takeSize() } }
		.onChange(of: workspace.findsInTerminal) { if isFocused { finding = finding ?? "" } }
		.onChange(of: host.findAsked) { finding = finding ?? "" }
		.onChange(of: drawn, initial: true) { _, now in if draws { workspace.draws(now, by: me, in: part, at: \.terminal) } }
		.onDisappear { if draws { workspace.draws(nil, by: me, in: part, at: \.terminal) } }
		// The pane with the keyboard is kept with the part: moved elsewhere, the part goes on with it. A terminal only
		// looked at, as the sidebar's keys show one, is not the part's own.
		.onChange(of: host.keyboardPane?.named) { _, pane in if !looks, terminal.panes.count > 1 { workspace.choose(pane, in: part) } }
		.onChange(of: host.refused) {
			keys.say(host.ended != nil ? "Not sent: the pane ended." : "Not sent: the terminal is not open yet.")
		}
		.onChange(of: host.lost) { keys.say("Not sent: the connection broke or the pane changed as it went.") }
		.accessibilityElement(children: .contain)
		.accessibilityLabel("Terminal \(terminal.title)")
	}

	private var waiting: some View {
		HStack(spacing: 8) {
			ProgressView().controlSize(.small)
			Text(computer.remote.isCurrent ? "Opening the terminal" : "\(computer.name) is away. The terminal goes on once it is back, with what you type.")
		}
		.font(.system(size: 11.5))
		.foregroundStyle(Color.quiet)
		.padding(.horizontal, 10)
		.frame(height: 26)
		.background(Color.card.opacity(0.9), in: .capsule)
		.padding(.top, 8)
	}

	private var keysWait: some View {
		Text(control.keysWait)
			.font(.system(size: 12.5))
			.padding(.horizontal, 12)
			.frame(height: 30)
			.background(Color.card, in: .capsule)
			.padding(16)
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

	private func act(_ action: TmuxKeys.Action, on screen: Screen) {
		// Another window takes the place of what the part shows, a conversation shown as its terminal too.
		let shown = workspace.parts.first { $0.id == part }?.item
		control.act(action, on: screen, of: terminal) { other in
			workspace.open(.terminal(computer: computer.id, id: other.id), in: part, replacing: shown)
		} own: { action in
			switch action {
			case .pane(let way): host.go(way, from: screen.pane)
			case .find: workspace.isFinding = true
			case .sidebar: workspace.askSidebar()
			case .zoom: host.zoom(screen.pane)
			case .copyMode: host.scrollMode(screen.pane)
			case .sendPrefix: if let prefix = keys.bindings?.prefix, !screen.send([.key(prefix)]) { host.refused += 1 }
			// One window only: the sidebar's order.
			case .window(.next), .window(.previous): workspace.step(action == .window(.next) ? 1 : -1, in: Lineup(desk.computers).all)
			default: break
			}
		}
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
