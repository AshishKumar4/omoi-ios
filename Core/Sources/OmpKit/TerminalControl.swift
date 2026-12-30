import Foundation
import Observation

/// What a terminal's keys and menus do with tmux, the same on the Mac and the iPhone: going between panes and windows,
/// renaming, and closing exactly what was asked about.
///
/// A key of the user's tmux keys runs nothing on the PC: what follows such a command can reach the right pane only once
/// the PC puts the keys and the commands of a window in one order (contract 3b). What only the app does works.
@MainActor @Observable public final class TerminalControl {
	/// A window to close, as it showed when this was asked: it closes with exactly those panes, each with its process.
	public struct Ending: Identifiable, Sendable {
		public let id = UUID()
		public var question: String
		public var terminal: Terminal
	}

	/// A new name for a window, being written.
	public struct Renaming: Identifiable, Sendable {
		public let id: String
		public var name: String

		public init(id: String, name: String) {
			self.id = id
			self.name = name
		}
	}

	public let keys = TmuxKeys()
	public var ending: Ending?
	public var renaming: Renaming?
	private let remote: Remote

	public init(remote: Remote) { self.remote = remote }

	/// Why a key of the user's tmux keys did nothing here.
	public var keysWait: String {
		remote.features.contains("input-stream") ? "Your tmux keys work here after the next update of this app." : "Your tmux keys work here after the next omp update on the PC."
	}

	/// Takes what was typed in a pane: the user's tmux keys first, then the program. It goes only to the opening of the
	/// pane and the process it was typed in. False when the pane cannot take it now, before its first picture or while the
	/// computer is not reached: the user is to see that.
	/// - Parameter act: does an action of the user's keys on the screen it was typed in.
	public func type(_ input: ScreenInput, in screen: Screen, act: @escaping (TmuxKeys.Action, Screen) -> Void) -> Bool {
		guard let bound = screen.bound, screen.takesInput else { return false }
		let taken = keys.take(input) { [weak self] action in
			self?.decided(in: screen, as: bound) { act(action, screen) }
		} otherwise: { [weak self] input in
			self?.decided(in: screen, as: bound) { screen.send([input]) }
		}
		return taken || screen.send([input])
	}

	/// Does an action of the user's tmux keys.
	/// - Parameters:
	///   - open: shows another window in the place of this one.
	///   - own: what only the app around can do, such as another pane, finding, zooming or going back to the list.
	public func act(_ action: TmuxKeys.Action, on screen: Screen, of terminal: Terminal, open: (Terminal) -> Void, own: (TmuxKeys.Action) -> Void) {
		switch action {
		case .window(.number(let number)):
			if let next = window(action, from: terminal) { open(next) } else { keys.say("This session has no window \(number).") }
		case .window:
			if let next = window(action, from: terminal) { open(next) } else { own(action) }
		case .keys: keys.showAll()
		case .pane, .find, .sidebar, .zoom, .copyMode, .sendPrefix: own(action)
		case .needsTmux(let why): keys.say("Only tmux itself can do this. \(why)")
		case .tmux, .newWindow, .rename, .closeWindow, .closePane, .closeOthers, .ending, .respawn: keys.say(keysWait)
		}
	}

	/// Asks before the window closes, and names what runs in it; only while every pane of it that shows here, in any
	/// part or from any list, runs what the list says, by id and process.
	public func askToClose(_ terminal: Terminal) {
		let ids = Set(terminal.panes.map(\.id))
		let shown = remote.screens.values.filter { ids.contains($0.pane.id) }
		if shown.contains(where: { screen in !terminal.panes.contains { $0.named == screen.pane.named } }) {
			return keys.say("This terminal runs something else now. Look at it again before you close it.")
		}
		let running = terminal.command.map { " \($0) runs in it." } ?? ""
		ending = Ending(question: "Close \(terminal.title)?\(running)", terminal: terminal)
	}

	public func end(_ ending: Ending) {
		let remote = remote
		Task {
			// Only with exactly the panes that showed, each with its process.
			do { _ = try await remote.ask(.close(ending.terminal.id, panes: ending.terminal.panes.map(\.named))) } catch { keys.say(error.localizedDescription) }
		}
	}

	public func rename(_ renaming: Renaming) {
		let remote = remote
		Task {
			do { _ = try await remote.ask(.rename(renaming.id, to: renaming.name)) } catch { keys.say(error.localizedDescription) }
		}
	}

	/// The window an action goes to among those of the same tmux session and server, by their numbers, as the hand knows
	/// them.
	public func window(_ action: TmuxKeys.Action, from terminal: Terminal) -> Terminal? {
		let windows = remote.windows(beside: terminal)
		let here = windows.firstIndex { $0.id == terminal.id } ?? 0
		switch action {
		case .window(.next): return windows.count > 1 ? windows[(here + 1) % windows.count] : nil
		case .window(.previous): return windows.count > 1 ? windows[(here - 1 + windows.count) % windows.count] : nil
		case .window(.last): return windows.filter { $0.id != terminal.id }.max { $0.activeAt < $1.activeAt }
		case .window(.number(let number)): return windows.first { $0.index == number }
		default: return nil
		}
	}

	/// What the keys decided, at once or once they were read, goes where it was typed while that is as it was.
	private func decided(in screen: Screen, as bound: Screen.Bound, _ go: () -> Void) {
		guard screen.bound == bound, screen.takesInput else { return keys.say("Not sent: the pane changed before your tmux keys were read.") }
		go()
	}
}
