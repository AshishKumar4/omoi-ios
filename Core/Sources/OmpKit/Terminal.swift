import Foundation

/// A tmux window of the computer, with its panes, as tmux lays them out.
public struct Terminal: Codable, Hashable, Sendable, Identifiable {
	public struct Pane: Codable, Hashable, Sendable, Identifiable {
		public var id: String
		/// The process it runs, which others start from.
		public var pid: Int
		/// Its terminal: a session on that terminal runs in this pane.
		public var tty: String
		/// What is typed in the window goes to it.
		public var active: Bool

		/// How a request names it: with its process, since another program can take the pane over under the same id.
		public var named: Named { Named(id: id, pid: pid) }

		public struct Named: Codable, Hashable, Sendable {
			public var id: String
			public var pid: Int
		}
	}

	/// Names it on its computer for as long as it and its tmux server live.
	public var id: String
	/// The tmux server it is on; a group belongs to its server.
	public var server: String?
	/// The tmux session it is in, and its place there.
	public var group: String
	public var index: Int
	/// The name a person gave it.
	public var name: String?
	/// What runs in its active pane; absent while its shell waits.
	public var command: String?
	public var cwd: String
	/// Epoch milliseconds of its last output.
	public var activeAt: Double
	/// tmux's `#{window_layout}`.
	public var layout: String
	public var panes: [Pane]

	public var activePane: Pane? { panes.first(where: \.active) ?? panes.first }
	/// What the sidebar calls it.
	public var title: String { name ?? command ?? folder }
	public var folder: String { cwd.split(separator: "/").last.map(String.init) ?? cwd }
}

/// All terminals, or what differs from the last list.
public struct TerminalListChange: Decodable, Hashable, Sendable {
	public var terminals: [Terminal]?
	public var changed: [Terminal]?
	public var gone: [String]?

	public init(terminals: [Terminal]? = nil, changed: [Terminal]? = nil, gone: [String]? = nil) {
		(self.terminals, self.changed, self.gone) = (terminals, changed, gone)
	}

	public func apply(to list: inout [String: Terminal]) {
		if let terminals { list = Dictionary(terminals.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last }) }
		for id in gone ?? [] { list[id] = nil }
		for terminal in changed ?? [] { list[terminal.id] = terminal }
	}
}

/// A color of a terminal: one of its 256, or one of its own.
public enum TerminalColor: Hashable, Sendable, Decodable {
	case index(Int)
	case rgb(UInt32)

	public init(from decoder: any Decoder) throws {
		let value = try decoder.singleValueContainer()
		if let index = try? value.decode(Int.self) {
			self = .index(index)
			return
		}
		let hex = try value.decode(String.self)
		guard hex.hasPrefix("#"), hex.count == 7, let rgb = UInt32(hex.dropFirst(), radix: 16) else {
			throw DecodingError.dataCorruptedError(in: value, debugDescription: "Not a color: \(hex)")
		}
		self = .rgb(rgb)
	}
}

/// How a run of cells looks.
public struct TerminalStyle: Hashable, Sendable, Decodable {
	public struct Traits: OptionSet, Hashable, Sendable {
		public let rawValue: UInt16
		public init(rawValue: UInt16) { self.rawValue = rawValue }
		public static let bold = Traits(rawValue: 1)
		public static let dim = Traits(rawValue: 2)
		public static let italic = Traits(rawValue: 4)
		public static let underline = Traits(rawValue: 8)
		public static let reverse = Traits(rawValue: 16)
		public static let strike = Traits(rawValue: 32)
		public static let overline = Traits(rawValue: 64)
		public static let blink = Traits(rawValue: 128)
		public static let hidden = Traits(rawValue: 256)

		init(letters: String) {
			let all: [Character: Traits] = ["b": .bold, "d": .dim, "i": .italic, "u": .underline, "r": .reverse, "s": .strike, "o": .overline, "k": .blink, "h": .hidden]
			self = letters.reduce(into: []) { $0.formUnion(all[$1] ?? []) }
		}
	}

	public var foreground: TerminalColor?
	public var background: TerminalColor?
	/// The color of the underline, when it has its own.
	public var underline: TerminalColor?
	public var traits: Traits = []
	/// 1 single, 2 double, 3 curly, 4 dotted, 5 dashed; with `traits` underline only.
	public var underlineShape = 1
	/// Columns each cell takes: 2 for wide characters.
	public var width = 1

	public static let plain = TerminalStyle()

	public init(foreground: TerminalColor? = nil, background: TerminalColor? = nil, underline: TerminalColor? = nil, traits: Traits = [], underlineShape: Int = 1, width: Int = 1) {
		(self.foreground, self.background, self.underline, self.traits) = (foreground, background, underline, traits)
		(self.underlineShape, self.width) = (underlineShape, width)
	}

	private enum Key: String, CodingKey { case f, b, u, a, l, w }

	public init(from decoder: any Decoder) throws {
		let object = try decoder.container(keyedBy: Key.self)
		foreground = try object.decodeIfPresent(TerminalColor.self, forKey: .f)
		background = try object.decodeIfPresent(TerminalColor.self, forKey: .b)
		underline = try object.decodeIfPresent(TerminalColor.self, forKey: .u)
		traits = Traits(letters: try object.decodeIfPresent(String.self, forKey: .a) ?? "")
		if let shape = try object.decodeIfPresent(Int.self, forKey: .l) {
			traits.insert(.underline)
			underlineShape = shape
		}
		width = try object.decodeIfPresent(Int.self, forKey: .w) ?? 1
	}
}

/// One line of a screen or of its history: runs of cells, each run with its style.
public struct TerminalLine: Hashable, Sendable {
	/// Cells in one style. The PC says where cells begin: a client never measures characters itself.
	public struct Run: Hashable, Sendable {
		public var text: String
		/// Code points of each cell, where some cell has more than one; nil is one code point each.
		public var clusters: [Int]?
		/// 0 is the plain style.
		public var style: Int

		public init(_ text: String, clusters: [Int]? = nil, style: Int = 0) {
			(self.text, self.clusters, self.style) = (text, clusters, style)
		}

		public var cells: Int { clusters?.count ?? text.unicodeScalars.count }
	}

	public var runs: [Run]
	/// It goes on from the line above it: the program wrote past the edge there.
	public var wrapped: Bool

	public init(runs: [Run] = [], wrapped: Bool = false) {
		self.runs = runs
		self.wrapped = wrapped
	}

	public var text: String { runs.map(\.text).joined() }
}

/// A line where it stands: a row of the screen, or the number of a line of history.
public struct PlacedLine: Hashable, Sendable, Decodable {
	public var at: Int
	public var line: TerminalLine

	/// `[y, runs, wrapped?]`. Runs are `[cells, style?, cells, style?, ...]`; cells are a string of one code point each, or
	/// an array of strings, one for each cell.
	public init(from decoder: any Decoder) throws {
		var list = try decoder.unkeyedContainer()
		at = try list.decode(Int.self)
		var runs: [TerminalLine.Run] = []
		var items = try list.nestedUnkeyedContainer()
		while !items.isAtEnd {
			if let text = try? items.decode(String.self) {
				runs.append(.init(text))
			} else if let cells = try? items.decode([String].self) {
				runs.append(.init(cells.joined(), clusters: cells.map(\.unicodeScalars.count)))
			} else {
				let style = try items.decode(Int.self)
				guard !runs.isEmpty else { throw DecodingError.dataCorruptedError(in: items, debugDescription: "A style before any text") }
				runs[runs.count - 1].style = style
			}
		}
		let wrapped = list.isAtEnd ? false : try list.decode(Bool.self)
		line = TerminalLine(runs: runs, wrapped: wrapped)
	}
}

/// One step of a screen: only what changed since the step before.
public struct ScreenStep: Decodable, Sendable {
	public struct Cursor: Hashable, Sendable, Decodable {
		public var y: Int
		public var x: Int
		/// DECSCUSR: 0 to 6, the odd ones and 0 blink.
		/// `x` is one past the last column while the next character wraps; the cursor is drawn in the last column then.
		public var shape: Int
		public var visible: Bool

		public init(y: Int, x: Int, shape: Int, visible: Bool) { (self.y, self.x, self.shape, self.visible) = (y, x, shape, visible) }

		public init(from decoder: any Decoder) throws {
			var list = try decoder.unkeyedContainer()
			(y, x, shape, visible) = (try list.decode(Int.self), try list.decode(Int.self), try list.decode(Int.self), try list.decode(Bool.self))
		}
	}

	/// It comes whole whenever a part of it changes; without `mouse` the program wants no mouse.
	public struct Modes: Hashable, Sendable, Decodable {
		public enum Mouse: String, Hashable, Sendable, Decodable { case click, drag, any }
		public var mouse: Mouse?
		public var alternate: Bool?
		public var title: String?
	}

	/// The client's name for the view.
	public var v: String
	public var n: Int
	/// The screen is blank after it; all rows that are not follow in the same step.
	public var size: [Int]?
	/// Lines the screen moved up, before `rows`. On the normal screen they became history.
	public var scroll: Int?
	public var rows: [PlacedLine]?
	public var styles: [String: TerminalStyle]?
	public var cursor: Cursor?
	public var modes: Modes?
	/// The number of the oldest line kept, and of the first line on the screen.
	public var lines: [Int]?
	/// The program copied this.
	public var clip: String?
	public var bell: Bool?
	/// False: another view sized the window since, and this one only looks now.
	public var sizes: Bool?
	/// Closed, changed, or a sentence for the user; nothing follows.
	public var end: String?
	/// A view that follows (CONTRACT 3b) goes on with this pane, the one tmux made active once its own ended: what is
	/// typed goes there from this step on.
	public var pane: Terminal.Pane.Named?
	/// This picture is complete up to that input (`Screen.typed`): it holds what the program made of it, and nothing that
	/// came after.
	public var typed: UInt64?
	/// Input for the pane that ended was dropped.
	public var lost: Bool?
}

/// History lines, as `{id, op:"lines"}` answers them: their numbers in place of rows.
public struct HistoryLines: Decodable, Sendable {
	public var rows: [PlacedLine]
	public var styles: [String: TerminalStyle]?
}

/// What `bindings` answers: the user's tmux prefix and what follows it.
public struct Bindings: Codable, Hashable, Sendable {
	public struct Key: Codable, Hashable, Sendable {
		/// tmux's name of the key, such as `%` or `C-o`.
		public var key: String
		public var command: String
		/// `-r`: it can be pressed again without the prefix, for `repeatTime`.
		public var `repeat`: Bool
	}

	public var prefix: String
	public var prefix2: String?
	/// Milliseconds.
	public var repeatTime: Int
	public var keys: [Key]
}
