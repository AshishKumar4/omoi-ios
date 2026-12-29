import Observation
import OmpKit
import SwiftUI

/// What a terminal's keys and menus do with tmux, the same on the Mac and the iPhone: commands on the pane, new
/// windows, going between windows, renaming, and closing exactly what was asked about.
@MainActor @Observable final class TerminalControl {
	/// What a confirmation ends: asked about what showed then, so that what ends is what was asked about.
	struct Ending: Identifiable {
		let id = UUID()
		var question: String
		/// The window and its panes, as they were shown.
		var terminal: Terminal
		var pane: Terminal.Pane
		/// A command to run as it is written; nil closes the window or the pane.
		var command: String?
		var window: Bool
		var button: String { command == nil ? "Close" : "Go on" }
	}

	/// A new name for a window, being written.
	struct Renaming: Identifiable {
		let id: String
		var name: String
	}

	let keys = TmuxKeys()
	var ending: Ending?
	var renaming: Renaming?
	private let remote: Remote

	init(remote: Remote) { self.remote = remote }

	/// Does an action of the user's tmux keys.
	/// - Parameters:
	///   - open: shows another window in the place of this one; it is only called while that place shows this one.
	///   - own: what only the app around can do, such as finding, zooming or going back to the list.
	func act(_ action: TmuxKeys.Action, on pane: Terminal.Pane, of terminal: Terminal, open: @escaping (Terminal) -> Void, own: (TmuxKeys.Action) -> Void) {
		switch action {
		case .tmux(let command): run(command, on: pane)
		case .newWindow(let command):
			let remote = remote
			Task {
				// tmux answers where it has the keys now: the new window, which opens once the list has it.
				let made: Commanded
				do { made = try await remote.ask(.command(command, on: pane), for: Commanded.self) } catch { return keys.say(error.localizedDescription) }
				for _ in 0..<50 {
					if let new = remote.terminals.first(where: { $0.id == made.terminal }) { return open(new) }
					try? await Task.sleep(for: .milliseconds(100))
				}
			}
		case .nextWindow, .previousWindow, .lastWindow, .window:
			if let next = window(action, from: terminal) { open(next) } else { own(action) }
		case .rename: renaming = Renaming(id: terminal.id, name: terminal.name ?? terminal.title)
		case .closeWindow: askToClose(terminal, pane: pane)
		case .closePane where terminal.panes.count == 1: askToClose(terminal, pane: pane)
		case .closePane: ending = Ending(question: "Close this pane?", terminal: terminal, pane: pane, command: nil, window: false)
		case .ending(let command, let question): ending = Ending(question: question, terminal: terminal, pane: pane, command: command, window: false)
		case .allKeys: keys.showAll()
		case .unknown(let command): keys.say("\(command) needs tmux itself.")
		case .find, .sidebar, .zoomPane, .copyMode, .sendPrefix: own(action)
		}
	}

	/// Asks before the window closes, and names what runs in it.
	func askToClose(_ terminal: Terminal, pane: Terminal.Pane? = nil) {
		guard let pane = pane ?? terminal.activePane else { return }
		let running = terminal.command.map { " \($0) runs in it." } ?? ""
		ending = Ending(question: "Close \(terminal.title)?\(running)", terminal: terminal, pane: pane, command: nil, window: true)
	}

	func end(_ ending: Ending) {
		let remote = remote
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

	func rename(_ renaming: Renaming) {
		let remote = remote
		Task {
			do { _ = try await remote.ask(.rename(renaming.id, to: renaming.name)) } catch { keys.say(error.localizedDescription) }
		}
	}

	func run(_ command: String, on pane: Terminal.Pane) {
		let remote = remote
		Task {
			do { _ = try await remote.ask(.command(command, on: pane)) } catch { keys.say(error.localizedDescription) }
		}
	}

	/// The window an action goes to among those of the same tmux session and server, by their numbers, as the hand knows
	/// them.
	func window(_ action: TmuxKeys.Action, from terminal: Terminal) -> Terminal? {
		let windows = remote.windows(beside: terminal)
		let here = windows.firstIndex { $0.id == terminal.id } ?? 0
		switch action {
		case .nextWindow: return windows.count > 1 ? windows[(here + 1) % windows.count] : nil
		case .previousWindow: return windows.count > 1 ? windows[(here - 1 + windows.count) % windows.count] : nil
		case .lastWindow: return windows.filter { $0.id != terminal.id }.max { $0.activeAt < $1.activeAt }
		case .window(let number): return windows.first { $0.index == number }
		default: return nil
		}
	}
}

extension View {
	/// The questions of a terminal: what closes, and its new name.
	func asks(for control: TerminalControl) -> some View {
		modifier(TerminalQuestions(control: control))
	}
}

private struct TerminalQuestions: ViewModifier {
	@Bindable var control: TerminalControl

	func body(content: Content) -> some View {
		content
			.confirmationDialog(control.ending?.question ?? "", isPresented: Binding(get: { control.ending != nil }, set: { if !$0 { control.ending = nil } }), titleVisibility: .visible, presenting: control.ending) { ending in
				Button(ending.button, role: .destructive) { control.end(ending) }
			} message: { _ in
				Text("What runs there ends.")
			}
			.alert("Rename the terminal", isPresented: Binding(get: { control.renaming != nil }, set: { if !$0 { control.renaming = nil } }), presenting: control.renaming) { renaming in
				TextField("Name", text: Binding(get: { control.renaming?.name ?? renaming.name }, set: { control.renaming?.name = $0 }))
				Button("Rename") { if let renaming = control.renaming { control.rename(renaming) } }
				Button("Cancel", role: .cancel) {}
			}
	}
}
