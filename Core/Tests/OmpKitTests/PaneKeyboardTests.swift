import Foundation
import Testing

@testable import OmpKit

private func window(active: String, panes: [String]) throws -> Terminal {
	let items = panes.map { #"{"id":"\#($0)","pid":\#(panes.firstIndex(of: $0)! + 100),"tty":"/dev/pts/\#($0)","active":\#($0 == active)}"# }
	let json = #"{"id":"w","server":"s","group":"0","index":0,"cwd":"/home/a","activeAt":0,"layout":"b25d,160x40,0,0{80x40,0,0,1,79x40,81,0,2}","panes":[\#(items.joined(separator: ","))]}"#
	return try JSONDecoder().decode(Terminal.self, from: Data(json.utf8))
}

/// The keyboard's place is the app's own: a click on B, back to A by key, and the PC's list that still has B active does
/// not pull the typing to B. Only a pane that is gone gives it up.
@Test func theKeyboardStaysWhereTheUserPutIt() throws {
	var keyboard = PaneKeyboard()
	let first = try window(active: "%1", panes: ["%1", "%2"])
	keyboard.update(first, first: "%1")
	#expect(keyboard.pane == "%1")
	// A click on %2, here alone.
	#expect(keyboard.give("%2", in: first) && keyboard.pane == "%2")
	// Back by the user's key: the one before.
	let back = try #require(keyboard.pane(.last, from: "%2", in: first))
	#expect(keyboard.give(back, in: first) && keyboard.pane == "%1")
	// The PC's list says %2 is active, for any reason: the keyboard stays.
	let later = try window(active: "%2", panes: ["%1", "%2"])
	#expect(!keyboard.update(later, first: "%2") && keyboard.pane == "%1")
	// Its pane is gone: then it goes to the first one asked for, or tmux's active one.
	let without = try window(active: "%2", panes: ["%2", "%3"])
	#expect(keyboard.update(without, first: "%1") && keyboard.pane == "%2")
	// Nothing is given to a pane the window does not have, and "the one before" is only one it has.
	#expect(!keyboard.give("%9", in: without) && keyboard.pane == "%2")
	#expect(keyboard.pane(.last, from: "%2", in: without) == nil)
	#expect(keyboard.pane(.next, from: "%2", in: without) == "%3")
}
