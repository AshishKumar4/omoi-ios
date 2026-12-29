import Foundation
import Observation

/// What is typed, pasted or clicked in a screen, for the program in its pane.
public enum ScreenInput: Encodable, Hashable, Sendable {
	case text(String)
	/// tmux's name of a key, such as `S-Enter` or `C-a`.
	case key(String)
	case paste(String)
	/// action, button, row, column, and the modifiers as letters of S, M, C.
	case mouse(String, String, Int, Int, String)

	private enum Key: String, CodingKey { case t, k, p, m }

	public func encode(to encoder: any Encoder) throws {
		var object = encoder.container(keyedBy: Key.self)
		switch self {
		case .text(let text): try object.encode(text, forKey: .t)
		case .key(let key): try object.encode(key, forKey: .k)
		case .paste(let text): try object.encode(text, forKey: .p)
		case .mouse(let action, let button, let y, let x, let mods):
			var list = object.nestedUnkeyedContainer(forKey: .m)
			try list.encode(action)
			try list.encode(button)
			try list.encode(y)
			try list.encode(x)
			try list.encode(mods)
		}
	}
}

/// One view of a pane: its screen as the computer keeps it, the history above it, and what the program asked for.
///
/// The computer sends what changed, never the program's bytes; each step is applied as it comes and acknowledged, so
/// the next one comes, and a slow network shows the newest state rather than a backlog.
@MainActor @Observable
public final class Screen {
	/// What a step changed, for whoever draws it.
	public struct Change: Sendable {
		/// Rows of the screen that are new.
		public var rows = IndexSet()
		/// Lines the screen moved up before.
		public var scrolled = 0
		/// Everything is new: another size, or another opening.
		public var all = false
	}

	public private(set) var pane: Terminal.Pane
	/// Its name on the wire; each opening has its own.
	public private(set) var view: String?
	public private(set) var columns = 0
	public private(set) var rows = 0
	@ObservationIgnored public private(set) var lines: [TerminalLine] = []
	@ObservationIgnored public private(set) var styles: [Int: TerminalStyle] = [0: .plain]
	@ObservationIgnored public private(set) var cursor: ScreenStep.Cursor?
	public private(set) var modes = ScreenStep.Modes()
	/// The number of the oldest line kept, and of the first line on the screen.
	public private(set) var first = 0
	public private(set) var top = 0
	/// Lines of history known here, by their number.
	@ObservationIgnored public private(set) var history: [Int: TerminalLine] = [:]
	/// This view gives the window its size; one that does not only looks.
	public private(set) var sizes: Bool
	/// It has shown since it was opened.
	public private(set) var hasShown = false
	/// Why it ended; nothing follows.
	public private(set) var ended: String?
	/// How often the program rang.
	public private(set) var bells = 0
	@ObservationIgnored public var onChange: (@MainActor (Change) -> Void)?
	/// The program copied this.
	@ObservationIgnored public var onClip: (@MainActor (String) -> Void)?

	private let remote: Remote
	/// The size it was opened with, for opening it again after a lost connection.
	private var wanted: (columns: Int, rows: Int)?
	private var asked: Set<Int> = []
	private static var made = 0

	public init(_ pane: Terminal.Pane, in remote: Remote, sizes: Bool) {
		self.pane = pane
		self.remote = remote
		self.sizes = sizes
	}

	/// Shows the pane at this size; with `sizes`, the window takes it.
	public func open(columns: Int, rows: Int) {
		wanted = (columns, rows)
		close()
		Self.made += 1
		let view = "v\(Self.made)"
		self.view = view
		(ended, hasShown) = (nil, false)
		remote.screens[view] = self
		send(Opening(v: view, pane: pane.named, columns: columns, rows: rows, sizes: sizes))
	}

	/// Opens the pane again as it was, as after a lost connection or once it runs something else.
	public func reopen(_ pane: Terminal.Pane? = nil) {
		if let pane { self.pane = pane }
		guard let wanted else { return }
		open(columns: wanted.columns, rows: wanted.rows)
	}

	public func resize(columns: Int, rows: Int) {
		guard let view, wanted.map({ $0 != (columns, rows) }) ?? true else { return }
		wanted = (columns, rows)
		send(Resize(v: view, size: [columns, rows]))
	}

	/// The window takes this view's size again.
	public func takeSize() {
		guard let view, !sizes else { return }
		sizes = true
		send(Sizing(v: view, sizes: true))
	}

	public func send(_ input: [ScreenInput]) {
		guard let view, ended == nil, !input.isEmpty else { return }
		send(Typed(v: view, input: input))
	}

	public func close() {
		guard let view else { return }
		self.view = nil
		remote.screens[view] = nil
		send(Closing(v: view))
	}

	/// The lines of history in `[from, to)` that are not known here, at most 500 at a time.
	public func loadHistory(from: Int, to: Int) async {
		guard let view else { return }
		let from = max(from, first)
		let to = min(to, top, from + 500)
		guard from < to, !asked.contains(from) else { return }
		asked.insert(from)
		defer { asked.remove(from) }
		guard let answer = try? await remote.ask(.lines(of: view, from: from, to: to), for: HistoryLines.self), self.view == view else { return }
		add(answer.styles)
		for placed in answer.rows where placed.at >= first { history[placed.at] = placed.line }
		onChange?(Change())
	}

	func apply(_ step: ScreenStep) {
		guard step.v == view else { return }
		var change = Change()
		if let size = step.size, size.count == 2 {
			(columns, rows) = (size[0], size[1])
			lines = Array(repeating: TerminalLine(), count: rows)
			change.all = true
		}
		add(step.styles)
		// The screen is in these modes now, the alternate one too.
		if let modes = step.modes { self.modes = modes }
		if let scroll = step.scroll, scroll > 0, !lines.isEmpty {
			let moved = min(scroll, lines.count)
			// On the normal screen they became history; the alternate screen only moved.
			if modes.alternate != true { for (index, line) in lines.prefix(moved).enumerated() { history[top + index] = line } }
			lines.removeFirst(moved)
			lines += Array(repeating: TerminalLine(), count: moved)
			change.scrolled = moved
		}
		for placed in step.rows ?? [] where lines.indices.contains(placed.at) {
			lines[placed.at] = placed.line
			change.rows.insert(placed.at)
		}
		if let cursor = step.cursor { self.cursor = cursor }
		if let numbers = step.lines, numbers.count == 2 {
			// What was kept below the oldest line is gone; the numbers are never used again for something else.
			if numbers[0] > first { history = history.filter { $0.key >= numbers[0] } }
			(first, top) = (numbers[0], numbers[1])
		}
		if let clip = step.clip { onClip?(clip) }
		if step.bell == true { bells += 1 }
		if let sizes = step.sizes { self.sizes = sizes }
		hasShown = true
		if let end = step.end {
			ended = end
			if let view { remote.screens[view] = nil }
			view = nil
		} else if let view {
			send(Acknowledged(v: view, ack: step.n))
		}
		onChange?(change)
	}

	/// The connection is back: the computer has forgotten the view.
	func connected() {
		if ended == nil { reopen() }
	}

	/// The connection is gone: what shows is the last known screen, and nothing typed reaches anyone until it is back.
	func disconnected() {
		hasShown = false
		onChange?(Change())
	}

	private func add(_ styles: [String: TerminalStyle]?) {
		for (id, style) in styles ?? [:] { if let id = Int(id) { self.styles[id] = style } }
	}

	private func send(_ frame: some Encodable & Sendable) {
		Task { try? await remote.send(frame) }
	}

	private struct Opening: Encodable, Sendable {
		var v: String
		var op = "view"
		var pane: Terminal.Pane.Named
		var columns: Int
		var rows: Int
		var sizes: Bool
	}

	private struct Resize: Encodable, Sendable {
		var v: String
		var size: [Int]
	}

	private struct Sizing: Encodable, Sendable {
		var v: String
		var sizes: Bool
	}

	private struct Typed: Encodable, Sendable {
		var v: String
		var input: [ScreenInput]
	}

	private struct Closing: Encodable, Sendable {
		var v: String
		var close = true
	}

	private struct Acknowledged: Encodable, Sendable {
		var v: String
		var ack: Int
	}
}
