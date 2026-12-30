import Foundation
import Observation
import OmoiCore

/// The user's own tmux keys in a terminal: their prefix, then what the command bound to the next key does.
///
/// What tmux can do by itself runs in tmux, on the pane; what would open a prompt of tmux opens one of this app; what
/// moves between windows moves between the terminals as the hand knows them.
@MainActor @Observable public final class TmuxKeys {
	/// What a key after the prefix asks for: the shared core's rule, the same as Home's and the other apps'.
	public typealias Action = KeyAction

	public private(set) var bindings: Bindings? { didSet { table = bindings.map(TmuxBindings.init) } }
	/// The keys as the core reads them.
	@ObservationIgnored private var table: TmuxBindings?
	/// The tmux server they are of: each has its own.
	private var server: String??
	/// The keys could not be read: everything goes to the program as it is.
	private var isWithout = false
	/// What was typed before the keys were known, in its order, until they are.
	@ObservationIgnored private var early: [(ScreenInput, (Action) -> Void, (ScreenInput) -> Void)] = []
	/// The prefix as tmux reads it, the core's: it is given the time of each key.
	@ObservationIgnored private let latch = PrefixLatch()
	/// The prefix was typed: the next key is one of its table.
	public private(set) var isPrefixed = false
	/// The keys show after half a second, so that a fast hand never sees them.
	public private(set) var showsKeys = false
	/// All of them, as `?` asks.
	public private(set) var showsAll = false
	/// Something the user should know, for a moment.
	public private(set) var notice: String?
	@ObservationIgnored private var waiting: Task<Void, Never>?

	public init() {}

	/// Reads the user's keys of the tmux server of that terminal, again at each connection, since the user can change
	/// them. What was typed before they were first known follows in its order, as far as the first key the app acts on:
	/// what came after that was typed for what showed before it, and is not sent.
	public func load(for terminal: Terminal, from remote: Remote) async {
		// A prefix typed before the connection changed is not one for what shows after it.
		cancel()
		if server != terminal.server { (server, bindings, isWithout) = (terminal.server, nil, false) }
		guard remote.isCurrent else { return }
		let read = try? await remote.ask(.bindings(of: terminal.id), for: Bindings.self)
		// Another server's terminal came meanwhile: these keys are not its keys.
		guard server == terminal.server else { return }
		// What was known stays when they cannot be read again.
		if let read { bindings = read }
		isWithout = bindings == nil
		let waiting = early
		early = []
		for (index, (input, run, otherwise)) in waiting.enumerated() {
			var acted = false
			if !take(input, run: { acted = true; run($0) }, otherwise: otherwise) { otherwise(input) }
			guard acted, index + 1 < waiting.count else { continue }
			cancel()
			return say("Not sent: what you typed after that key, before your tmux keys were read.")
		}
	}

	/// Takes a key that is for the keys, or leaves it to the program. Until the keys are known, a key could be the
	/// prefix: it waits.
	public func take(_ input: ScreenInput, run: @escaping (Action) -> Void, otherwise: @escaping (ScreenInput) -> Void) -> Bool {
		if bindings == nil, !isWithout {
			early.append((input, run, otherwise))
			return true
		}
		guard let table, let name = Self.name(of: input) else {
			cancel()
			return false
		}
		let took = latch.take(bindings: table, key: name, nowMs: UInt64(Date.now.timeIntervalSince1970 * 1000))
		isPrefixed = latch.isPrefixed()
		switch took {
		case .program:
			return false
		case .prefix:
			notice = nil
			waiting?.cancel()
			waiting = Task {
				try? await Task.sleep(for: .milliseconds(500))
				if !Task.isCancelled, isPrefixed { showsKeys = true }
			}
		case .act(let action, _):
			hide()
			run(action)
		case .unbound:
			hide()
			notice = "\(table.prefix) \(name) is not one of your tmux keys."
		case .letGo:
			hide()
		}
		return true
	}

	public func cancel() {
		latch.cancel()
		isPrefixed = false
		hide()
	}

	private func hide() {
		waiting?.cancel()
		showsKeys = false
		showsAll = false
	}

	public func showAll() {
		showsKeys = true
		showsAll = true
	}

	public func say(_ text: String?) { notice = text }

	/// tmux's name of what was typed: a key, or a character on its own.
	public nonisolated static func name(of input: ScreenInput) -> String? {
		switch input {
		case .key(let name): name
		case .text(" "): "Space"
		case .text(let text) where text.count == 1: text
		default: nil
		}
	}

	/// What the command bound to a key does here.
	public nonisolated static func action(_ command: String) -> Action { keyAction(written: command) }

	/// The words a key's command is known by in the panel: the core's, else the command itself.
	public nonisolated static func words(for command: String) -> String { keyWords(written: command) ?? command }
}

extension TmuxBindings {
	init(_ bindings: Bindings) {
		self.init(prefix: bindings.prefix, prefix2: bindings.prefix2, repeatTime: UInt64(max(0, bindings.repeatTime)), keys: bindings.keys.map { TmuxBinding(key: $0.key, command: $0.command, repeat: $0.repeat) })
	}
}
