import Foundation
import Observation

/// The user's own tmux keys in a terminal: their prefix, then what the command bound to the next key does.
///
/// What tmux can do by itself runs in tmux, on the pane; what would open a prompt of tmux opens one of this app; what
/// moves between windows moves between the terminals as the hand knows them.
@MainActor @Observable public final class TmuxKeys {
	/// What a key after the prefix asks for.
	public enum Action: Equatable, Sendable {
		/// A command tmux runs on the pane by itself.
		case tmux(String)
		case newWindow(String)
		case nextWindow, previousWindow, lastWindow
		case window(Int)
		/// Another pane of the window, as the app shows it.
		case pane(Way)
		case find
		case rename
		/// The window, with the panes it shows now.
		case closeWindow
		/// The pane, as it runs now.
		case closePane
		/// A command that ends what runs, as it is written: asked first.
		case ending(String, question: String)
		case sidebar
		case zoomPane
		case copyMode
		case sendPrefix
		case allKeys
		/// tmux itself is needed for it.
		case unknown(String)
	}

	/// Where a key for another pane goes: to its side, the next or the one before in tmux's order, or back to the one
	/// that had the keys before.
	public enum Way: Equatable, Sendable {
		case side(TmuxLayout.Side)
		case next, previous, last
	}

	private enum Mode: Equatable {
		case idle
		case prefixed
		/// Keys bound with `-r` work without the prefix until then.
		case repeating(until: Date)
	}

	public private(set) var bindings: Bindings?
	/// The tmux server they are of: each has its own.
	private var server: String??
	/// The keys could not be read: everything goes to the program as it is.
	private var isWithout = false
	/// What was typed before the keys were known, in its order, until they are.
	@ObservationIgnored private var early: [(ScreenInput, (Action) -> Void, (ScreenInput) -> Void)] = []
	private var mode = Mode.idle
	/// The keys show after half a second, so that a fast hand never sees them.
	public private(set) var showsKeys = false
	/// All of them, as `?` asks.
	public private(set) var showsAll = false
	/// Something the user should know, for a moment.
	public private(set) var notice: String?
	@ObservationIgnored private var waiting: Task<Void, Never>?

	public var isPrefixed: Bool { mode == .prefixed }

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
		guard let bindings, let name = Self.name(of: input) else {
			cancel()
			return false
		}
		switch mode {
		case .idle:
			guard name == bindings.prefix || name == bindings.prefix2 else { return false }
			mode = .prefixed
			notice = nil
			waiting?.cancel()
			waiting = Task {
				try? await Task.sleep(for: .milliseconds(500))
				if !Task.isCancelled, mode == .prefixed { showsKeys = true }
			}
			return true
		case .prefixed:
			let binding = bindings.keys.first { $0.key == name }
			cancel()
			if name == "Escape", binding == nil { return true }
			guard let binding else {
				notice = "\(bindings.prefix) \(name) is not one of your tmux keys."
				return true
			}
			if binding.repeat { mode = .repeating(until: .now + Double(bindings.repeatTime) / 1000) }
			run(Self.action(binding.command))
			return true
		case .repeating(let until):
			guard Date.now < until, let binding = bindings.keys.first(where: { $0.key == name && $0.repeat }) else {
				mode = .idle
				return take(input, run: run, otherwise: otherwise)
			}
			mode = .repeating(until: .now + Double(bindings.repeatTime) / 1000)
			run(Self.action(binding.command))
			return true
		}
	}

	public func cancel() {
		waiting?.cancel()
		mode = .idle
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

	/// What the command bound to a key does here. Prompts and confirmations of tmux are this app's own.
	public nonisolated static func action(_ command: String) -> Action {
		var command = command
		// `confirm-before -p "kill-pane #P? (y/n)" kill-pane -a`: the command after its flags, which is asked here.
		if command.hasPrefix("confirm-before ") { command = Self.confirmed(command) }
		var words = command.split(separator: " ").map(String.init)
		// `command-prompt -I "#W" { rename-window "%%" }` is the prompt of this app.
		if words.first == "command-prompt", command.contains("rename-window") { words = ["rename-window"] }
		guard let first = words.first else { return .unknown(command) }
		let flags = Set(words.dropFirst())
		switch first {
		case "send-prefix": return .sendPrefix
		case "new-window": return .newWindow(command)
		case "next-window": return .nextWindow
		case "previous-window": return .previousWindow
		case "last-window": return .lastWindow
		case "last-pane": return .pane(.last)
		case "select-pane":
			// Another pane of the window, as the app shows them; any other runs as written.
			switch words.dropFirst().joined(separator: " ") {
			case "-L": return .pane(.side(.left))
			case "-R": return .pane(.side(.right))
			case "-U": return .pane(.side(.up))
			case "-D": return .pane(.side(.down))
			case "-t :.+": return .pane(.next)
			case "-t :.-": return .pane(.previous)
			default: return .tmux(command)
			}
		case "select-window":
			// `-t :=3`, `-t :3`, `-t 3`: a window of this session by its number. One of another session, or one by its name,
			// needs tmux itself.
			let target = words.drop(while: { $0 != "-t" }).dropFirst().first ?? ""
			let number = target.drop(while: { $0 == ":" || $0 == "=" })
			guard !number.isEmpty, number.allSatisfy(\.isASCII), number.allSatisfy(\.isNumber), let index = Int(number) else { return .unknown(command) }
			return .window(index)
		case "choose-tree", "choose-session", "choose-window", "choose-client": return .find
		case "rename-window": return .rename
		// Only the plain ones close what shows; one with flags ends something else, and runs as it is written.
		case "kill-pane" where flags.isEmpty: return .closePane
		case "kill-window" where flags.isEmpty: return .closeWindow
		case "kill-pane": return .ending(command, question: flags.contains("-a") ? "Close the other panes of this window?" : "\(command)?")
		case "kill-window": return .ending(command, question: flags.contains("-a") ? "Close the other windows?" : "\(command)?")
		case "respawn-pane" where flags.contains("-k"), "respawn-window" where flags.contains("-k"):
			return .ending(command, question: "Start again what runs in this \(first == "respawn-pane" ? "pane" : "window")? What runs there now ends.")
		case "detach-client": return .sidebar
		case "copy-mode": return .copyMode
		case "list-keys": return .allKeys
		case "resize-pane" where flags.contains("-Z"): return .zoomPane
		case "split-window", "resize-pane", "swap-pane", "break-pane", "join-pane", "move-pane", "next-layout", "previous-layout", "select-layout",
			"rotate-window", "paste-buffer", "run-shell", "last-pane", "clear-history", "respawn-pane", "pipe-pane", "display-panes":
			return .tmux(command)
		default: return .unknown(command)
		}
	}

	/// What `confirm-before` runs once it is confirmed: what follows its flags and the values of `-c`, `-p` and `-t`,
	/// which can be quoted and hold spaces.
	nonisolated static func confirmed(_ command: String) -> String {
		var rest = Substring(command).dropFirst("confirm-before".count)
		func word() -> Substring {
			rest = rest.drop { $0 == " " }
			guard let quote = rest.first, quote == "\"" || quote == "'" else {
				let end = rest.firstIndex(of: " ") ?? rest.endIndex
				defer { rest = rest[end...] }
				return rest[..<end]
			}
			let end = rest.dropFirst().firstIndex(of: quote).map { rest.index(after: $0) } ?? rest.endIndex
			defer { rest = rest[end...] }
			return rest[..<end]
		}
		while true {
			let before = rest
			let flag = word()
			guard flag.hasPrefix("-") else { return String(before.drop { $0 == " " }) }
			if ["-c", "-p", "-t"].contains(flag) { _ = word() }
		}
	}

	/// The words a key's command is known by in the panel.
	public nonisolated static func words(for command: String) -> String {
		switch action(command) {
		case .newWindow: "new window"
		case .tmux(let command) where command.hasPrefix("split-window"): command.contains("-h") ? "split side by side" : "split below"
		case .tmux(let command) where command.hasPrefix("resize-pane"): "resize the pane"
		case .tmux(let command) where command.hasPrefix("swap-pane"): "swap panes"
		case .tmux(let command) where command.hasPrefix("next-layout") || command.hasPrefix("select-layout"): "another layout"
		case .tmux(let command) where command.hasPrefix("paste-buffer"): "paste"
		case .tmux(let command) where command.hasPrefix("break-pane"): "pane to its own window"
		case .tmux(let command): command
		case .zoomPane: "only this pane"
		case .closeWindow: "close the window"
		case .closePane: "close the pane"
		case .ending(let command, _): command
		case .rename: "rename"
		case .nextWindow: "next window"
		case .previousWindow: "previous window"
		case .lastWindow: "the window before"
		case .window: "window by number"
		case .pane(.last): "the pane before"
		case .pane: "go to a pane"
		case .find: "find and go to anything"
		case .copyMode: "scroll and copy"
		case .sidebar: "back to the list"
		case .sendPrefix: "the prefix to the program"
		case .allKeys: "all of them"
		case .unknown(let command): command
		}
	}
}
