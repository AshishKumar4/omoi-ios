import Foundation

/// Where tmux puts each pane of a window, in cells, read from `#{window_layout}`: `b25d,80x24,0,0{40x24,0,0,1,39x24,41,0,2}`.
public struct TmuxLayout: Equatable, Sendable {
	public struct Cell: Equatable, Sendable {
		public var x: Int
		public var y: Int
		public var width: Int
		public var height: Int

		public init(x: Int, y: Int, width: Int, height: Int) {
			(self.x, self.y, self.width, self.height) = (x, y, width, height)
		}
	}

	/// The whole window.
	public var size: (width: Int, height: Int)
	/// Each pane by its number, the digits of its id `%4`.
	public var panes: [Int: Cell]

	public static func == (a: Self, b: Self) -> Bool { a.size == b.size && a.panes == b.panes }

	public init?(_ text: String) {
		// The checksum comes first.
		guard let comma = text.firstIndex(of: ",") else { return nil }
		var reader = Reader(text: Array(text[text.index(after: comma)...]))
		var panes: [Int: Cell] = [:]
		guard let whole = reader.cell(into: &panes), reader.isAtEnd else { return nil }
		size = (whole.width, whole.height)
		self.panes = panes
	}

	/// Where a pane is: `default.4242@3%7` is pane 7 of the layout.
	public func place(of pane: String) -> Cell? {
		pane.split(separator: "%").last.flatMap { Int($0) }.flatMap { panes[$0] }
	}

	public enum Side: Equatable, Sendable { case left, right, up, down }

	/// The pane on that side of `id` among `ids`, as tmux goes there: one across the border beside it, or, from the edge of
	/// the window, one at the other edge. Of several, the one that shares the most of its side with it, the first of them
	/// in their order.
	public func beside(_ id: String, among ids: [String], towards side: Side) -> String? {
		guard let here = place(of: id) else { return nil }
		let (width, height) = size
		func meets(_ there: Cell) -> Bool {
			switch side {
			case .left: there.x + there.width + 1 == here.x || (here.x == 0 && there.x + there.width == width)
			case .right: here.x + here.width + 1 == there.x || (here.x + here.width == width && there.x == 0)
			case .up: there.y + there.height + 1 == here.y || (here.y == 0 && there.y + there.height == height)
			case .down: here.y + here.height + 1 == there.y || (here.y + here.height == height && there.y == 0)
			}
		}
		func shared(_ there: Cell) -> Int {
			side == .left || side == .right
				? min(here.y + here.height, there.y + there.height) - max(here.y, there.y)
				: min(here.x + here.width, there.x + there.width) - max(here.x, there.x)
		}
		var best: (id: String, shared: Int)?
		for other in ids where other != id {
			guard let there = place(of: other), meets(there), shared(there) > best?.shared ?? 0 else { continue }
			best = (other, shared(there))
		}
		return best?.id
	}

	/// The first cell a room shows of a window larger than it, along one side: all of the pane with the keyboard where it
	/// fits, otherwise the part of it with the cursor. What shows now stays as long as that holds, so that it does not jump.
	/// - Parameters:
	///   - shown: the first cell shown now.
	///   - room: the cells the room has.
	///   - whole: the cells of the window.
	///   - pane: the cells of the pane with the keyboard.
	///   - cursor: the cell of its cursor.
	public static func shown(from shown: Int, room: Int, whole: Int, pane: Range<Int>, cursor: Int?) -> Int {
		let (lowest, highest): (Int, Int)
		if pane.count <= room {
			(lowest, highest) = (pane.upperBound - room, pane.lowerBound)
		} else if let cursor {
			// A cursor past the pane, as while its size changes, stands at its edge.
			let at = min(max(cursor, pane.lowerBound), pane.upperBound - 1)
			(lowest, highest) = (max(at + 1 - room, pane.lowerBound), min(at, pane.upperBound - room))
		} else {
			(lowest, highest) = (pane.lowerBound, pane.upperBound - room)
		}
		return min(max(min(max(shown, lowest), highest), 0), max(0, whole - room))
	}

	private struct Reader {
		let text: [Character]
		var at = 0
		var isAtEnd: Bool { at == text.count }

		mutating func number() -> Int? {
			let start = at
			while at < text.count, text[at].isNumber { at += 1 }
			return at > start ? Int(String(text[start..<at])) : nil
		}

		mutating func take(_ character: Character) -> Bool {
			guard at < text.count, text[at] == character else { return false }
			at += 1
			return true
		}

		/// `WxH,X,Y` and then `,id`, `{...}` or `[...]`.
		mutating func cell(into panes: inout [Int: Cell]) -> Cell? {
			guard let width = number(), take("x"), let height = number(), take(","), let x = number(), take(","), let y = number() else { return nil }
			let cell = Cell(x: x, y: y, width: width, height: height)
			if take("{") || take("[") {
				repeat {
					guard self.cell(into: &panes) != nil else { return nil }
				} while take(",")
				guard take("}") || take("]") else { return nil }
				return cell
			}
			guard take(","), let id = number() else { return nil }
			panes[id] = cell
			return cell
		}
	}
}
