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
	@State private var keys = TmuxKeys()
	@State private var host = TerminalHost.Model()
	@State private var renaming: String?
	@State private var ending: Ending?
	@State private var finding: String?
	@Environment(\.takesKeyboard) private var takesKeyboard
	@Environment(\.keyboardAsked) private var keyboardAsked

	var body: some View {
		TerminalHost(computer: computer, terminal: terminal, first: pane, isFocused: isFocused && !looks, sizes: !looks, state: host, size: 13 * Look.shared.size, asked: keyboardAsked) { input, pane in
			keys.take(input, run: { act($0, on: pane) }, otherwise: { host.send($0, to: pane) })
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
		// Until the screen is here, what is typed goes nowhere, and the part says why.
		.overlay(alignment: .top) { if !host.isShown, host.ended == nil { waiting } }
		.overlay(alignment: .top) { if host.onlyLooks, !isFocused, !looks { looking } }
		.task(id: [computer.remote.isCurrent ? "on" : "off", terminal.server ?? ""]) { await keys.load(for: terminal, from: computer.remote) }
		.onAppear { host.tookKeyboard = { if !looks { takesKeyboard() } } }
		.onChange(of: isFocused) { if isFocused, !looks { host.takeSize() } }
		.onChange(of: workspace.findsInTerminal) { if isFocused { finding = finding ?? "" } }
		.alert("Rename the terminal", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
			TextField("Name", text: Binding(get: { renaming ?? "" }, set: { renaming = $0 }))
			Button("Rename") { if let name = renaming { Task { _ = try? await computer.remote.ask(.rename(terminal.id, to: name)) } } }
			Button("Cancel", role: .cancel) {}
		}
		.confirmationDialog(ending?.question ?? "", isPresented: Binding(get: { ending != nil }, set: { if !$0 { ending = nil } }), presenting: ending) { ending in
			Button(ending.command == nil ? "Close" : "Go on", role: .destructive) { end(ending) }
		} message: { _ in
			Text("What runs there ends.")
		}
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

	/// What a confirmation ends: asked about what showed then, so that what ends is what was asked about.
	private struct Ending {
		var question: String
		/// The window and its panes, as they were shown.
		var terminal: Terminal
		var pane: Terminal.Pane
		/// A command to run as it is written; nil closes the window or the pane.
		var command: String?
		var window: Bool
	}

	private func act(_ action: TmuxKeys.Action, on pane: Terminal.Pane) {
		let remote = computer.remote
		switch action {
		case .tmux(let command): run(command, on: pane)
		case .newWindow(let command):
			let item = Item.terminal(computer: computer.id, id: terminal.id)
			let (known, terminal, part) = (Set(remote.terminals.map(\.id)), terminal, part)
			Task {
				do { _ = try await remote.ask(.command(command, on: pane)) } catch { return keys.say(error.localizedDescription) }
				// tmux opened it; here it opens once the list has it, where the keys were typed, if that still shows this.
				for _ in 0..<50 {
					if let new = remote.terminals.first(where: { !known.contains($0.id) && $0.server == terminal.server && $0.group == terminal.group }) {
						return workspace.open(.terminal(computer: computer.id, id: new.id), in: part, replacing: item)
					}
					try? await Task.sleep(for: .milliseconds(100))
				}
			}
		case .nextWindow, .previousWindow, .lastWindow, .window: go(action)
		case .find: workspace.isFinding = true
		case .rename: renaming = terminal.name ?? terminal.title
		case .closeWindow: ending = Ending(question: "Close \(terminal.title)?", terminal: terminal, pane: pane, command: nil, window: true)
		case .closePane: ending = Ending(question: terminal.panes.count == 1 ? "Close \(terminal.title)?" : "Close this pane?", terminal: terminal, pane: pane, command: nil, window: terminal.panes.count == 1)
		case .ending(let command, let question): ending = Ending(question: question, terminal: terminal, pane: pane, command: command, window: false)
		case .sidebar: workspace.askSidebar()
		case .zoomPane: host.zoom(pane)
		case .copyMode: host.scrollMode(pane)
		case .sendPrefix: if let prefix = keys.bindings?.prefix { host.send(.key(prefix), to: pane) }
		case .allKeys: keys.showAll()
		case .unknown(let command): keys.say("\(command) needs tmux itself.")
		}
	}

	private func run(_ command: String, on pane: Terminal.Pane) {
		Task {
			do { _ = try await computer.remote.ask(.command(command, on: pane)) } catch { keys.say(error.localizedDescription) }
		}
	}

	/// Windows of the same tmux session of the same server by their numbers, as the hand knows them; with one window
	/// only, the sidebar's order.
	private func go(_ action: TmuxKeys.Action) {
		let windows = computer.remote.terminals.filter { $0.server == terminal.server && $0.group == terminal.group }.sorted { $0.index < $1.index }
		let here = windows.firstIndex { $0.id == terminal.id } ?? 0
		let next: Terminal?
		switch action {
		case .nextWindow: next = windows.count > 1 ? windows[(here + 1) % windows.count] : nil
		case .previousWindow: next = windows.count > 1 ? windows[(here - 1 + windows.count) % windows.count] : nil
		case .lastWindow: next = windows.filter { $0.id != terminal.id }.max { $0.activeAt < $1.activeAt }
		case .window(let number): next = windows.first { $0.index == number }
		default: next = nil
		}
		if let next { workspace.open(.terminal(computer: computer.id, id: next.id)) } else if action == .nextWindow || action == .previousWindow {
			workspace.step(action == .nextWindow ? 1 : -1, in: Lineup(desk.computers).all)
		}
	}

	private func end(_ ending: Ending) {
		let remote = computer.remote
		Task {
			do {
				if let command = ending.command {
					_ = try await remote.ask(.command(command, on: ending.pane))
				} else if ending.window {
					// Only with exactly the panes that showed, each with its process.
					_ = try await remote.ask(.close(ending.terminal.id, panes: ending.terminal.panes))
				} else {
					_ = try await remote.ask(.command("kill-pane", on: ending.pane))
				}
			} catch { keys.say(error.localizedDescription) }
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
