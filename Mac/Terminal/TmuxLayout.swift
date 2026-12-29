import Foundation

/// Where tmux puts each pane of a window, in cells, read from `#{window_layout}`: `b25d,80x24,0,0{40x24,0,0,1,39x24,41,0,2}`.
struct TmuxLayout: Equatable {
	struct Cell: Equatable {
		var x: Int
		var y: Int
		var width: Int
		var height: Int
	}

	/// The whole window.
	var size: (width: Int, height: Int)
	/// Each pane by its number, the digits of its id `%4`.
	var panes: [Int: Cell]

	static func == (a: Self, b: Self) -> Bool { a.size == b.size && a.panes == b.panes }

	init?(_ text: String) {
		// The checksum comes first.
		guard let comma = text.firstIndex(of: ",") else { return nil }
		var reader = Reader(text: Array(text[text.index(after: comma)...]))
		var panes: [Int: Cell] = [:]
		guard let whole = reader.cell(into: &panes), reader.isAtEnd else { return nil }
		size = (whole.width, whole.height)
		self.panes = panes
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
