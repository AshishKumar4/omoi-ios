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
	/// The keys could not be read, or not in time: everything goes to the program as it is.
	private var isWithout = false
	/// What was typed before the keys were known, from the first key that could be the prefix on, in its order.
	@ObservationIgnored private var early: [(input: ScreenInput, isMeant: () -> Bool, run: (Action) -> Void, otherwise: (ScreenInput) -> Void)] = []
	/// How long that waits for the keys.
	static let patience = Duration.seconds(2)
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
	/// them; until then those known from before stand in. What waited for them follows in its order, as far as the first
	/// key the app acts on: what came after that was typed for what showed before it, and is not sent.
	public func load(for terminal: Terminal, from remote: Remote) async {
		// A prefix typed before the connection changed is not one for what shows after it.
		cancel()
		if server != terminal.server {
			(server, bindings, isWithout) = (terminal.server, remote.knownKeys(of: terminal.server), false)
			// What waited for the keys goes before what is typed from now on.
			if bindings != nil { release() }
		}
		guard remote.isCurrent else { return }
		let read = try? await remote.readKeys(of: terminal)
		// Another server's terminal came meanwhile: these keys are not its keys.
		guard server == terminal.server else { return }
		// What was known stays when they cannot be read again.
		if let read { bindings = read }
		isWithout = bindings == nil
		release()
	}

	/// What waited goes on, as the keys say now.
	private func release() {
		let waiting = early
		early = []
		for (index, (input, isMeant, run, otherwise)) in waiting.enumerated() {
			// A prefix typed for a screen that is gone is none for the next one's keys.
			guard isMeant() else {
				cancel()
				say("Not sent: the pane changed before your tmux keys were read.")
				continue
			}
			var acted = false
			if !take(input, run: { acted = true; run($0) }, otherwise: otherwise) { otherwise(input) }
			guard acted, index + 1 < waiting.count else { continue }
			cancel()
			return say("Not sent: what you typed after that key, before your tmux keys were read.")
		}
	}

	/// Takes a key that is for the keys, or leaves it to the program. Text goes at once; a key that could be the prefix
	/// waits until the keys are known, for a moment, and what is typed after it waits with it, as long as `isMeant`.
	public func take(_ input: ScreenInput, isMeant: @escaping () -> Bool = { true }, run: @escaping (Action) -> Void, otherwise: @escaping (ScreenInput) -> Void) -> Bool {
		if bindings == nil, !isWithout, !early.isEmpty || Self.couldBePrefix(input) {
			early.append((input, isMeant, run, otherwise))
			if early.count == 1 {
				Task {
					try? await Task.sleep(for: Self.patience)
					guard bindings == nil, !early.isEmpty else { return }
					isWithout = true
					release()
				}
			}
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

	/// Whether a user can have it as their prefix: with Ctrl or Alt held, or a function key.
	private static func couldBePrefix(_ input: ScreenInput) -> Bool {
		guard case .key(let name) = input else { return false }
		return name.hasPrefix("C-") || name.hasPrefix("M-") || name.wholeMatch(of: /F\d+/) != nil
	}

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
