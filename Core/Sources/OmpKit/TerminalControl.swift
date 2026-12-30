import Foundation
import Observation

/// What a terminal's keys and menus do with tmux, the same on the Mac and the iPhone: commands on the pane, new
/// windows, going between windows, renaming, and closing exactly what was asked about.
@MainActor @Observable public final class TerminalControl {
	/// What a confirmation ends: asked about what showed then, so that what ends is what was asked about.
	public struct Ending: Identifiable, Sendable {
		public let id = UUID()
		public var question: String
		/// The window and its panes, as they were shown.
		public var terminal: Terminal
		/// The pane the keys were typed in, with the process it ran when this was asked: the computer runs the command on
		/// nothing else, also once the pane runs something else. A whole window closed from a list has none.
		public var pane: Terminal.Pane?
		/// A command to run as it is written; nil closes the window or the pane.
		public var command: String?
		public var window: Bool
		public var button: String { command == nil ? "Close" : "Go on" }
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

	/// The panes of a window as the app shows them, for what is typed in them.
	public struct Panes {
		/// The screen of a pane shown here.
		public var screen: @MainActor (Terminal.Pane.Named) -> Screen?
		/// The keyboard goes to the pane of that screen, as tmux's keys went there.
		public var focus: @MainActor (Screen) -> Void
		/// Does an action of the user's tmux keys typed in that screen.
		public var act: @MainActor (TmuxKeys.Action, Screen) -> Void

		public init(
			screen: @escaping @MainActor (Terminal.Pane.Named) -> Screen?, focus: @escaping @MainActor (Screen) -> Void,
			act: @escaping @MainActor (TmuxKeys.Action, Screen) -> Void
		) {
			(self.screen, self.focus, self.act) = (screen, focus, act)
		}
	}

	/// What was typed after a command of the user's keys, in its order, until tmux answered where it left the keys and that
	/// pane shows. Contract 3b makes the keys and the commands of a window one stream that the computer puts in order; until
	/// the computer does, the app keeps what follows a command.
	private struct Waiting {
		enum Typed {
			case input(ScreenInput)
			/// What the keys decided meanwhile, as for a prefix typed before the keys were read.
			case action(TmuxKeys.Action)
		}

		let id = UUID()
		/// Where the command was typed: what waits is bound to that opening of the pane, as it ran that process.
		let from: Screen.Bound
		let origin: Screen
		/// What the command does, in words.
		let words: String
		/// Where tmux has the keys after it.
		var to: Terminal.Pane.Named?
		var typed: [Typed] = []
	}

	/// The longest time the pane where a command left the keys takes to show: the computer reads its windows each second
	/// and tells of a change within 150 ms, and the first picture comes once the view of the pane is open.
	static let shownWithin = Duration.seconds(3)

	public let keys = TmuxKeys()
	public var ending: Ending?
	public var renaming: Renaming?
	private let remote: Remote
	@ObservationIgnored private var waiting: Waiting?
	@ObservationIgnored private var panes: Panes?

	public init(remote: Remote) { self.remote = remote }

	/// Takes what was typed in a pane: the user's tmux keys first, then the program. While a command of those keys runs,
	/// it waits for the pane where tmux leaves the keys. False when the pane cannot take it now, before its first picture
	/// or while the computer is not reached: the user is to see that.
	public func type(_ input: ScreenInput, in screen: Screen, panes: Panes) -> Bool {
		self.panes = panes
		if waiting != nil {
			waiting?.typed.append(.input(input))
			return true
		}
		guard let bound = screen.bound, screen.takesInput else { return false }
		let taken = keys.take(input) { [weak self] action in
			self?.decided(.action(action), in: screen, as: bound)
		} otherwise: { [weak self] input in
			self?.decided(.input(input), in: screen, as: bound)
		}
		return taken || screen.send([input])
	}

	/// A pane shows a picture: what waits for it goes now, in its order, as if it was typed there. The keyboard goes there
	/// first, as tmux's keys did.
	public func shows(_ screen: Screen) {
		guard let wait = waiting, let to = wait.to, screen.pane.named == to, let bound = screen.bound, screen.takesInput, let panes else { return }
		guard wait.origin.bound == wait.from else { return drop(wait, lost: "Not sent: what was typed after \(wait.words), since the pane changed meanwhile.") }
		waiting = nil
		panes.focus(screen)
		for typed in wait.typed {
			switch typed {
			case .input(let input): _ = type(input, in: screen, panes: panes)
			case .action: decided(typed, in: screen, as: bound)
			}
		}
	}

	/// The user chose another pane: what waits for a command is not for it.
	public func moved() {
		guard let wait = waiting else { return }
		drop(wait, lost: "Not sent: what was typed after \(wait.words), since you went to another pane.")
	}

	/// Does an action of the user's tmux keys.
	/// - Parameters:
	///   - open: shows another window in the place of this one; it is only called while that place shows this one.
	///   - own: what only the app around can do, such as finding, zooming or going back to the list.
	public func act(_ action: TmuxKeys.Action, on screen: Screen, of terminal: Terminal, open: @escaping (Terminal) -> Void, own: (TmuxKeys.Action) -> Void) {
		switch action {
		case .tmux(let command), .newWindow(let command): run(command, on: screen, of: terminal, open: open)
		case .nextWindow, .previousWindow, .lastWindow:
			if let next = window(action, from: terminal) { open(next) } else { own(action) }
		case .window(let number):
			if let next = window(action, from: terminal) { open(next) } else { keys.say("This session has no window \(number).") }
		case .rename: renaming = Renaming(id: terminal.id, name: terminal.name ?? terminal.title)
		case .closeWindow: askToClose(terminal, screen: screen)
		case .closePane where terminal.panes.count == 1: askToClose(terminal, screen: screen)
		case .closePane: ending = Ending(question: "Close this pane?", terminal: terminal, pane: screen.pane, command: nil, window: false)
		case .ending(let command, let question): ending = Ending(question: question, terminal: terminal, pane: screen.pane, command: command, window: false)
		case .allKeys: keys.showAll()
		case .unknown(let command): keys.say("\(command) needs tmux itself.")
		case .find, .sidebar, .zoomPane, .copyMode, .sendPrefix: own(action)
		}
	}

	/// Asks before the window closes, and names what runs in it.
	/// - Parameter screen: the pane the keys were typed in; from a list, none.
	public func askToClose(_ terminal: Terminal, screen: Screen? = nil) {
		let running = terminal.command.map { " \($0) runs in it." } ?? ""
		ending = Ending(question: "Close \(terminal.title)?\(running)", terminal: terminal, pane: screen?.pane, command: nil, window: true)
	}

	public func end(_ ending: Ending) {
		let remote = remote
		Task {
			do {
				if ending.window {
					// Only with exactly the panes that showed, each with its process.
					_ = try await remote.ask(.close(ending.terminal.id, panes: ending.terminal.panes))
				} else if let pane = ending.pane {
					_ = try await remote.ask(.command(ending.command ?? "kill-pane", on: pane), for: Commanded.self)
				}
			} catch { keys.say(error.localizedDescription) }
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
		case .nextWindow: return windows.count > 1 ? windows[(here + 1) % windows.count] : nil
		case .previousWindow: return windows.count > 1 ? windows[(here - 1 + windows.count) % windows.count] : nil
		case .lastWindow: return windows.filter { $0.id != terminal.id }.max { $0.activeAt < $1.activeAt }
		case .window(let number): return windows.first { $0.index == number }
		default: return nil
		}
	}

	/// What the keys decided, at once or once they were read: it waits behind a command that began meanwhile, and
	/// otherwise goes where it was typed, while that is as it was.
	private func decided(_ typed: Waiting.Typed, in screen: Screen, as bound: Screen.Bound) {
		if waiting != nil {
			waiting?.typed.append(typed)
			return
		}
		guard screen.bound == bound, screen.takesInput, let panes else { return keys.say("Not sent: the pane changed before your tmux keys were read.") }
		switch typed {
		case .input(let input): screen.send([input])
		case .action(let action): panes.act(action, screen)
		}
	}

	/// Runs a command of the user's keys on the pane of `screen`, after what was typed there before it. What is typed after
	/// it waits for the pane where tmux leaves the keys, and goes there once that pane shows. It is not sent, and the user
	/// hears it, when the command fails, when the keys went to another window, or when the pane it was typed in changed.
	private func run(_ command: String, on screen: Screen, of terminal: Terminal, open: @escaping (Terminal) -> Void) {
		guard let from = screen.bound else { return keys.say("Not run: the pane is not open.") }
		let wait = Waiting(from: from, origin: screen, words: TmuxKeys.words(for: command))
		waiting = wait
		let remote = remote
		Task {
			let made: Commanded
			do { made = try await screen.run(command) } catch {
				let reason = error.localizedDescription
				return drop(wait, lost: "Not sent: what was typed after \(wait.words), which failed: \(reason)", otherwise: reason)
			}
			guard waiting?.id == wait.id else { return }
			waiting?.to = made.pane
			guard made.terminal == terminal.id else {
				drop(wait, lost: "Not sent: what was typed while another window opened.")
				// That window takes the place of this one once the list has it.
				let clock = ContinuousClock()
				let until = clock.now + Self.shownWithin
				while clock.now < until {
					if let other = remote.terminals.first(where: { $0.id == made.terminal }) { return open(other) }
					try? await Task.sleep(for: .milliseconds(100))
				}
				return
			}
			if let shown = panes?.screen(made.pane) { shows(shown) }
			try? await Task.sleep(for: Self.shownWithin)
			drop(wait, lost: "Not sent: what was typed after \(wait.words), since its pane did not show.")
		}
	}

	/// Ends that wait if it still waits: what was typed in it is not sent.
	/// - Parameters:
	///   - lost: what the user hears when anything was typed.
	///   - otherwise: what the user hears when nothing was.
	private func drop(_ wait: Waiting, lost: String, otherwise: String? = nil) {
		let isCurrent = waiting?.id == wait.id
		let dropped = isCurrent && waiting?.typed.isEmpty == false
		if isCurrent { waiting = nil }
		if let words = dropped ? lost : otherwise { keys.say(words) }
	}
}
