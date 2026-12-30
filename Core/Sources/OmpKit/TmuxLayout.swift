import Foundation
import OmoiCore

/// Where tmux puts each pane of a window, in cells, as the shared core reads `#{window_layout}`:
/// `b25d,80x24,0,0{40x24,0,0,1,39x24,41,0,2}`.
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

	public typealias Side = PaneSide

	/// The whole window.
	public var size: (width: Int, height: Int)
	/// Each pane by its number, the digits of its id `%4`.
	public var panes: [Int: Cell]
	private let text: String

	public static func == (a: Self, b: Self) -> Bool { a.text == b.text }

	public init?(_ text: String) {
		guard let laid = tmuxLayout(text: text) else { return nil }
		size = (Int(laid.columns), Int(laid.rows))
		panes = Dictionary(uniqueKeysWithValues: laid.panes.map { (Int($0.pane), Cell(x: Int($0.x), y: Int($0.y), width: Int($0.columns), height: Int($0.rows))) })
		self.text = text
	}

	/// Where a pane is: `default.4242@3%7` is pane 7 of the layout.
	public func place(of pane: String) -> Cell? { paneNumber(id: pane).flatMap { panes[Int($0)] } }

	/// The pane on that side of `id` among `ids`, as tmux goes there: one across the border beside it, or, from the edge of
	/// the window, one at the other edge.
	public func beside(_ id: String, among ids: [String], towards side: Side) -> String? { paneBeside(layout: text, id: id, among: ids, side: side) }

	/// The first cell a room shows of a window larger than it, along one side: all of the pane with the keyboard where it
	/// fits, otherwise the part of it with the cursor; what shows from `shown` now stays as long as that holds.
	public static func shown(from shown: Int, room: Int, whole: Int, pane: Range<Int>, cursor: Int?) -> Int {
		Int(shownFrom(shown: Int64(shown), room: Int64(room), whole: Int64(whole), paneFrom: Int64(pane.lowerBound), paneTo: Int64(pane.upperBound), cursor: cursor.map(Int64.init)))
	}
}
