import Foundation
import Observation

/// A terminal of the PC on a phone (CONTRACT 5a), all that is not drawing: which pane fills the screen, the screen that
/// shows it, its size, the key row's Ctrl and Alt, and what is typed. One started on the phone has the phone's size;
/// one that was there already is looked at as it is, until the user asks for "Fit to this iPhone". Leaving, the
/// background and a lost connection give the size back. Nothing of it runs while it is not on screen.
@MainActor @Observable public final class PhoneTerminal {
	/// What the top of the screen says, if anything.
	public enum Condition: Equatable, Sendable {
		/// The window is gone from the list.
		case closed
		/// Its pane ended; one that runs something else can be shown again.
		case ended(String, canShowAgain: Bool)
		/// The computer is not reached: nothing typed is sent until it is back.
		case unreached(String)
		case opening
		/// The window has the size of another screen, wider than this one fits.
		case atOtherSize
	}

	public let remote: Remote
	public let terminalID: String
	/// Started on this phone: it has the phone's size from the start, and the keyboard comes up.
	public let startedHere: Bool
	public let control: TerminalControl
	public let latch = KeyLatch()
	public private(set) var screen: Screen?
	/// The pane on the screen, the app's own choice: the one asked for, or tmux's active one, until the user goes to
	/// another; once it is gone, the one the screen went on with.
	private var choice = PaneKeyboard()
	/// The pane asked for first: a session's own.
	private let first: String?
	/// The pane the screen was made for, or went on with last: when it differs from the screen's, the screen followed.
	private var madeFor: String?
	/// On the screen of the phone now: what is typed and opened only goes while it is.
	public private(set) var isOnScreen = false

	public init(remote: Remote, terminalID: String, pane first: String? = nil, startedHere: Bool) {
		(self.remote, self.terminalID, self.first, self.startedHere) = (remote, terminalID, first, startedHere)
		control = TerminalControl(remote: remote)
	}

	public var terminal: Terminal? { remote.terminals.first { $0.id == terminalID } }
	public var keys: TmuxKeys { control.keys }

	/// The pane that shows, as the list tells the window now.
	public var pane: Terminal.Pane? {
		guard let terminal else { return nil }
		return terminal.panes.first { $0.id == choice.pane } ?? terminal.panes.first { $0.id == first } ?? terminal.activePane
	}

	/// Brings the screen in line with the window: a screen of its own for the pane that shows. True when a new one was
	/// made; of a terminal started here, the keyboard comes up then.
	@discardableResult public func show() -> Bool {
		guard isOnScreen, let terminal else { return false }
		// The screen went on with the pane tmux made active, once its own ended: that is the one that shows now.
		if let screen, screen.pane.id != madeFor {
			madeFor = screen.pane.id
			choice.give(screen.pane.id, in: terminal)
		}
		choice.update(terminal, first: first ?? terminal.activePane?.id ?? "")
		guard let pane, screen?.pane.id != pane.id else { return false }
		screen?.close()
		screen = Screen(pane, in: remote, sizes: startedHere, follows: true)
		madeFor = pane.id
		return true
	}

	/// Reads the user's tmux keys for this window's server, again at each connection; what is typed before them waits.
	public func loadKeys() async {
		if let terminal { await keys.load(for: terminal, from: remote) }
	}

	/// The next pane of the window, or the one before, as its map goes.
	public func step(_ by: Int) {
		guard let terminal, terminal.panes.count > 1, let here = pane else { return }
		let index = terminal.panes.firstIndex { $0.id == here.id } ?? 0
		let next = terminal.panes[(index + by % terminal.panes.count + terminal.panes.count) % terminal.panes.count]
		if choice.give(next.id, in: terminal) { show() }
	}

	/// The terminal is on the screen of the phone.
	public func appear() {
		isOnScreen = true
		show()
		active()
	}

	/// The user left it: the size goes back, and nothing of it goes on.
	public func leave() {
		isOnScreen = false
		screen?.close()
	}

	/// The app went to the background: the size goes back, as when leaving; it shows again when the app is back.
	public func background() { screen?.close() }

	/// The app is back in front: the screen opens again, looking, since the window can be another screen's by now.
	public func active() {
		guard isOnScreen, let screen, screen.view == nil, screen.ended == nil else { return }
		screen.reopen()
	}

	/// "Fit to this iPhone": the window takes this screen's size.
	public func fit() { screen?.takeSize() }

	/// Shows a pane that ended or runs something else again, as the list knows it now.
	public func showAgain() { screen?.reopen(pane) }

	/// What the top of the screen says, given how many columns and rows fit.
	public func condition(fitting columns: Int?) -> Condition? {
		if terminal == nil, remote.isCurrent { return .closed }
		if let ended = screen?.ended { return .ended(ended == "closed" ? "This pane is closed." : ended == "changed" ? "It runs something else now." : ended, canShowAgain: ended != "closed") }
		if !remote.isCurrent { return .unreached("\(remote.name) is not reached. Nothing typed is sent until it is back.") }
		guard let screen else { return nil }
		if !screen.hasShown { return .opening }
		if let columns, !screen.sizes, screen.columns > columns { return .atOtherSize }
		return nil
	}

	/// What was typed on the keyboard or the key row, with Ctrl and Alt as they stand, through the user's tmux keys to
	/// the program.
	/// - Parameter own: what only the app around can do: going back to the list, or putting the keyboard away.
	public func type(_ input: ScreenInput, open: @escaping (Terminal) -> Void, own: @escaping (TmuxKeys.Action) -> Void) {
		let input = latch.apply(to: input)
		guard let screen, control.type(input, in: screen, act: { [weak self] action, _ in self?.act(action, open: open, own: own) }) else { return refused() }
	}

	/// A paste goes as one, also through the prefix.
	public func paste(_ text: String, open: @escaping (Terminal) -> Void, own: @escaping (TmuxKeys.Action) -> Void) {
		guard !text.isEmpty else { return }
		type(.paste(text), open: open, own: own)
	}

	/// An action of the user's tmux keys, from the keyboard or the key row's menu.
	public func act(_ action: TmuxKeys.Action, open: @escaping (Terminal) -> Void, own: (TmuxKeys.Action) -> Void) {
		guard let terminal, let screen else { return }
		control.act(action, on: screen, of: terminal) { [weak self] other in
			// Only while this terminal is still the one on the phone's screen.
			if self?.isOnScreen == true { open(other) }
		} own: { action in
			switch action {
			case .sendPrefix: if let prefix = keys.bindings?.prefix, !screen.send([.key(prefix)]) { refused() }
			// One pane fills the screen: the next and the one before, as the map goes.
			case .pane(.next), .pane(.side(.right)), .pane(.side(.down)): step(1)
			case .pane(.previous), .pane(.side(.left)), .pane(.side(.up)): step(-1)
			case .pane(.last): if let previous = choice.previous, let terminal = self.terminal, choice.give(previous, in: terminal) { show() }
			default: own(action)
			}
		}
	}

	private func refused() {
		keys.say(remote.isCurrent ? "Not sent: the terminal is not open yet." : "Not sent: \(remote.name) is not reached.")
	}
}
