import Testing

@testable import OmpKit

/// The owner's window: 239 by 65 cells, split into 82 and 156 columns, the right one into 32 rows over 32. A smaller part
/// shows the pane with the keyboard whole where it fits, and otherwise the part of it with the cursor.
@Test func aSmallerPartShowsThePaneWithTheKeyboard() throws {
	let layout = try #require(TmuxLayout("b1f2,239x65,0,0{82x65,0,0,1,156x65,83,0[156x32,83,0,2,156x32,83,33,3]}"))
	#expect(layout.size == (239, 65))
	#expect(layout.place(of: "default.4242@3%1") == TmuxLayout.Cell(x: 0, y: 0, width: 82, height: 65))
	#expect(layout.place(of: "default.4242@3%3") == TmuxLayout.Cell(x: 83, y: 33, width: 156, height: 32))
	#expect(layout.place(of: "default.4242@3%4") == nil)

	// A room of 150 by 40 cells, the keyboard in the lower right pane: its rows all show, its columns from its left edge
	// as far as the cursor allows.
	let (room, pane) = ((columns: 150, rows: 40), try #require(layout.place(of: "%3")))
	func shown(from now: (x: Int, y: Int), cursor: (x: Int, y: Int), in place: TmuxLayout.Cell) -> (x: Int, y: Int) {
		(
			TmuxLayout.shown(from: now.x, room: room.columns, whole: 239, pane: place.x..<(place.x + place.width), cursor: place.x + cursor.x),
			TmuxLayout.shown(from: now.y, room: room.rows, whole: 65, pane: place.y..<(place.y + place.height), cursor: place.y + cursor.y)
		)
	}
	#expect(shown(from: (0, 0), cursor: (10, 5), in: pane) == (83, 25))
	// The cursor near the right edge of the pane: the room goes along as far as needed, and no farther.
	#expect(shown(from: (83, 25), cursor: (150, 5), in: pane) == (84, 25))
	// What shows stays while the cursor and the pane are in sight.
	#expect(shown(from: (86, 25), cursor: (17, 5), in: pane) == (86, 25))
	// The left pane fits across, not down: its cursor sets the rows.
	let left = try #require(layout.place(of: "%1"))
	#expect(shown(from: (84, 25), cursor: (3, 60), in: left) == (0, 25))
	#expect(shown(from: (0, 25), cursor: (3, 2), in: left) == (0, 2))
	// A cursor past the pane, as while its size changes, stands at its edge.
	#expect(shown(from: (0, 0), cursor: (400, 0), in: pane) == (89, 25))
	// A room larger than the window shows it from its corner.
	#expect(TmuxLayout.shown(from: 30, room: 300, whole: 239, pane: 83..<239, cursor: 100) == 0)
	#expect(TmuxLayout("no layout") == nil)

	// The panes beside, as tmux goes there: across the border, or round from the edge of the window.
	let ids = ["default.1@3%1", "default.1@3%2", "default.1@3%3"]
	#expect(layout.beside(ids[2], among: ids, towards: .up) == ids[1] && layout.beside(ids[2], among: ids, towards: .left) == ids[0])
	#expect(layout.beside(ids[1], among: ids, towards: .down) == ids[2] && layout.beside(ids[2], among: ids, towards: .down) == ids[1])
	// Both share as much of the side of the left pane: the first of them.
	#expect(layout.beside(ids[0], among: ids, towards: .right) == ids[1] && layout.beside(ids[0], among: ids, towards: .left) == ids[1])
	#expect(layout.beside(ids[0], among: ids, towards: .up) == nil)
}
