import Foundation
import Observation
import OmpKit

/// What a part shows.
enum Item: Codable, Hashable {
	/// A session, by its conversation where it has one: a session resumed in another process keeps it.
	case session(computer: String, conversation: String?, pid: Int)
	case terminal(computer: String, id: String)

	var computer: String {
		switch self {
		case .session(let computer, _, _), .terminal(let computer, _): computer
		}
	}
}

/// One part of the window beside the sidebar.
struct Part: Codable, Hashable, Identifiable {
	var id = UUID()
	var item: Item?
	/// A session shows its terminal in place of its conversation.
	var showsTerminal = false
}

/// How the parts share the window.
indirect enum Arrangement: Codable, Hashable {
	enum Axis: String, Codable { case across, down }

	case part(Part)
	/// `first` takes `share` of the room, `second` the rest.
	case split(Axis, Arrangement, Arrangement, share: Double)

	var parts: [Part] {
		switch self {
		case .part(let part): [part]
		case .split(_, let first, let second, _): first.parts + second.parts
		}
	}

	/// Where each part is, in a window of size 1 by 1.
	func frames(in rect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) -> [UUID: CGRect] {
		switch self {
		case .part(let part): return [part.id: rect]
		case .split(let axis, let first, let second, let share):
			let (one, two) = axis == .across
				? rect.divided(atDistance: rect.width * share, from: .minXEdge)
				: rect.divided(atDistance: rect.height * share, from: .minYEdge)
			return first.frames(in: one).merging(second.frames(in: two)) { a, _ in a }
		}
	}

	/// The same layout with that part changed.
	func changing(_ id: UUID, _ change: (Part) -> Arrangement?) -> Arrangement? {
		switch self {
		case .part(let part): return part.id == id ? change(part) : self
		case .split(let axis, let first, let second, let share):
			switch (first.changing(id, change), second.changing(id, change)) {
			case (let one?, let two?): return .split(axis, one, two, share: share)
			// A part that is gone leaves its room to the other.
			case (let one?, nil): return one
			case (nil, let two?): return two
			case (nil, nil): return nil
			}
		}
	}

	/// The same layout with the split at this path given another share.
	func sharing(_ path: [Bool], _ share: Double) -> Arrangement {
		guard case .split(let axis, let first, let second, let old) = self else { return self }
		guard let step = path.first else { return .split(axis, first, second, share: share) }
		let rest = Array(path.dropFirst())
		return step ? .split(axis, first, second.sharing(rest, share), share: old) : .split(axis, first.sharing(rest, share), second, share: old)
	}
}

/// What one window shows: its parts, which of them has the keyboard, and how the sidebar looks.
@MainActor @Observable final class Workspace {
	enum SidebarLook: String, Codable { case full, slim, hidden }

	private(set) var layout: Arrangement {
		didSet {
			// The keyboard and the zoom are always on a part that is there: what the menus act on is what shows as focused.
			if !parts.contains(where: { $0.id == focus }) { focus = parts[0].id }
			if let zoomed, !parts.contains(where: { $0.id == zoomed }) { self.zoomed = nil }
		}
	}
	var focus: UUID
	/// Only this part shows, until it is asked for again.
	var zoomed: UUID?
	var sidebar = SidebarLook.full
	var sidebarWidth = 272.0
	/// What the keys move over in the sidebar, shown in the part with the keyboard as it is: looking changes nothing.
	var preview: Item?
	/// Find and go to anything.
	var isFinding = false { didSet { if !isFinding { giveKeyboard() } } }
	/// Each ask gives the keyboard back to the part that has it, after the sidebar or the palette had it: also when
	/// nothing changed in that part, which therefore would not take it by itself.
	private(set) var keyboardAsked = 0
	/// Each ask finds in the history of the terminal with the keyboard.
	var findsInTerminal = 0
	/// Each ask gives the sidebar the keyboard.
	private(set) var sidebarAsked = 0
	/// What a sheet asks for now.
	var asking: Asking?
	/// Parts as they were when the app started: their terminals only look, until the user goes into them. A window that
	/// another screen sizes now is not taken back because the app started again.
	private(set) var restored: Set<UUID> = []

	enum Asking: Identifiable, Hashable {
		case newSession(computer: String)
		case newTerminal(computer: String)
		/// Of a session: its controls, what it changed, its todos.
		case controls(computer: String, pid: Int)
		case changes(computer: String, pid: Int)
		case todos(computer: String, pid: Int)
		case agents(computer: String, pid: Int, first: String?)
		/// What is left of the accounts of a computer.
		case usage(computer: String)
		var id: Self { self }
	}

	init() {
		let first = Part()
		layout = .part(first)
		focus = first.id
	}

	var parts: [Part] { layout.parts }
	var focused: Part? { parts.first { $0.id == focus } }

	/// The user went into the part: what it shows is theirs to size and type into.
	func enter(_ part: UUID) {
		if restored.contains(part) { restored.remove(part) }
		if focus != part { focus = part }
	}

	/// Opens it in the part with the keyboard, or brings forward the part that shows it already.
	func open(_ item: Item, terminal: Bool = false) {
		preview = nil
		restored.remove(focus)
		if let shown = parts.first(where: { $0.item == item && $0.showsTerminal == terminal }) {
			focus = shown.id
			// Only one part shows: it is the one with the keyboard.
			if zoomed != nil { zoomed = shown.id }
			return
		}
		change(focus) { part in
			var part = part
			(part.item, part.showsTerminal) = (item, terminal)
			return .part(part)
		}
	}

	/// What a request started is opened where it was asked for, and only while that part still shows what it showed
	/// then: an answer that comes late replaces nothing the user has moved on to.
	func open(_ item: Item, in part: UUID, replacing old: Item?) {
		guard let target = parts.first(where: { $0.id == part }), target.item == old else { return }
		change(part) { part in
			var part = part
			(part.item, part.showsTerminal) = (item, false)
			return .part(part)
		}
	}

	/// In a new part beside the one with the keyboard; one that shows it already only takes the keyboard.
	func openBeside(_ item: Item) {
		if parts.contains(where: { $0.item == item && !$0.showsTerminal }) { return open(item) }
		split(.across)
		open(item)
	}

	func split(_ axis: Arrangement.Axis) {
		let new = Part()
		change(focus) { .split(axis, .part($0), .part(new), share: 0.5) }
		zoomed = nil
		focus = new.id
	}

	/// Closes the part with the keyboard; false when it is the only one, which the window closes with.
	func closePart() -> Bool {
		guard parts.count > 1, let focused else { return false }
		let frames = layout.frames()
		change(focused.id) { _ in nil }
		zoomed = nil
		// The keyboard goes to the part nearest to where it was.
		let place = frames[focused.id].map { CGPoint(x: $0.midX, y: $0.midY) } ?? .zero
		focus = layout.frames().min { $0.value.distance(to: place) < $1.value.distance(to: place) }?.key ?? parts[0].id
		return true
	}

	/// The keyboard goes to the part on that side.
	func go(_ side: Side) {
		let frames = layout.frames()
		guard let here = frames[focus] else { return }
		let candidates = frames.filter { id, frame in
			guard id != focus else { return false }
			switch side {
			case .left: return frame.maxX <= here.minX + 0.001
			case .right: return frame.minX >= here.maxX - 0.001
			case .up: return frame.maxY <= here.minY + 0.001
			case .down: return frame.minY >= here.maxY - 0.001
			}
		}
		let center = CGPoint(x: here.midX, y: here.midY)
		if let next = candidates.min(by: { $0.value.distance(to: center) < $1.value.distance(to: center) }) {
			enter(next.key)
			if zoomed != nil { zoomed = next.key }
		}
	}

	enum Side { case left, right, up, down }

	func toggleZoom() { zoomed = zoomed == nil && parts.count > 1 ? focus : nil }

	/// The session in the part with the keyboard shows its terminal, or its conversation again.
	func toggleTerminal() {
		change(focus) { part in
			guard case .session = part.item else { return .part(part) }
			var part = part
			part.showsTerminal.toggle()
			return .part(part)
		}
	}

	func setShare(_ path: [Bool], _ share: Double) { layout = layout.sharing(path, min(max(share, 0.15), 0.85)) }

	func toggleSidebar() { sidebar = sidebar == .hidden ? .full : .hidden }

	func giveKeyboard() { keyboardAsked += 1 }

	/// The sidebar takes the keyboard, as tmux's detach goes back to the list.
	func askSidebar() {
		if sidebar == .hidden { sidebar = .full }
		sidebarAsked += 1
	}

	/// The entry after or before the one in the part with the keyboard, in the order of the sidebar.
	func step(_ by: Int, in all: [Lineup.Entry]) {
		guard !all.isEmpty else { return }
		let here = focused?.item.flatMap { item in all.firstIndex { $0.matches(item) } }
		open(all[here.map { ($0 + by + all.count) % all.count } ?? (by > 0 ? 0 : all.count - 1)].item)
	}
	func toggleSlimSidebar() { sidebar = sidebar == .slim ? .full : .slim }

	/// The item is gone: a part that showed it shows nothing.
	func forget(_ item: Item) {
		for part in parts where part.item == item {
			change(part.id) { part in
				var part = part
				(part.item, part.showsTerminal) = (nil, false)
				return .part(part)
			}
		}
	}

	private func change(_ id: UUID, _ change: (Part) -> Arrangement?) {
		layout = layout.changing(id, change) ?? .part(Part())
	}

	// MARK: Kept

	struct Saved: Codable {
		var layout: Arrangement
		var focus: UUID
		var zoomed: UUID?
		var sidebar: SidebarLook
		var sidebarWidth: Double
	}

	var saved: Saved { Saved(layout: layout, focus: focus, zoomed: zoomed, sidebar: sidebar, sidebarWidth: sidebarWidth) }

	func restore(_ saved: Saved) {
		focus = saved.focus
		zoomed = saved.zoomed
		layout = saved.layout
		restored = Set(layout.parts.map(\.id))
		sidebar = saved.sidebar
		sidebarWidth = saved.sidebarWidth
	}
}

extension CGRect {
	fileprivate func distance(to point: CGPoint) -> CGFloat { hypot(midX - point.x, midY - point.y) }
}
