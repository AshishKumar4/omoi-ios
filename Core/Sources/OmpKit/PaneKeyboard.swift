/// Which pane of a tmux window has the keyboard here: the app's own choice, which nothing else moves. tmux's active pane
/// decides only the first time, and when the pane with the keyboard is gone; a click and the user's pane keys move it
/// here alone, and the PC's list never takes it to another pane while its pane is there.
public struct PaneKeyboard: Equatable, Sendable {
	/// The pane that has it.
	public private(set) var pane: String?
	/// The one that had it before, for tmux's "last pane".
	public private(set) var previous: String?

	public init() {}

	/// The window as the list tells it now. True when the keyboard went to another pane.
	@discardableResult public mutating func update(_ terminal: Terminal, first: String) -> Bool {
		guard pane.map({ id in !terminal.panes.contains { $0.id == id } }) ?? true else { return false }
		return set(terminal.panes.contains { $0.id == first } ? first : terminal.activePane?.id)
	}

	/// The user gave it to that pane. True when it moved.
	@discardableResult public mutating func give(_ id: String, in terminal: Terminal) -> Bool {
		guard terminal.panes.contains(where: { $0.id == id }) else { return false }
		return set(id)
	}

	/// The pane it goes to from `id` by the user's key: on that side in the layout, the next or the one before in tmux's
	/// order, or the one that had it before.
	public func pane(_ way: TmuxKeys.Way, from id: String, in terminal: Terminal) -> String? {
		guard let here = terminal.panes.firstIndex(where: { $0.id == id }) else { return nil }
		let ids = terminal.panes.map(\.id)
		return switch way {
		case .side(let side): TmuxLayout(terminal.layout)?.beside(id, among: ids, towards: side)
		case .next: ids[(here + 1) % ids.count]
		case .previous: ids[(here - 1 + ids.count) % ids.count]
		case .last: previous.flatMap { previous in ids.contains(previous) ? previous : nil }
		}
	}

	private mutating func set(_ next: String?) -> Bool {
		guard next != pane else { return false }
		(previous, pane) = (pane, next)
		return true
	}
}
