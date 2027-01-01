import Foundation
import Observation
import OmpKit

/// What a part shows.
/// What "New" makes: a session of omp, or a terminal of its own.
enum NewKind: String, Hashable {
	case session, terminal
}

enum Item: Codable, Hashable {
	/// A session, by its conversation where it has one: a session resumed in another process keeps it.
	case session(computer: String, conversation: String?, pid: Int)
	case terminal(computer: String, id: String)
	/// An agent of a session: what it wrote and did, as a session's conversation shows.
	case agent(computer: String, conversation: String?, pid: Int, agent: String)
	/// A file of a computer, by its whole path, at the lines a link pointed at.
	case file(computer: String, path: String, lines: ClosedRange<Int>?)
	/// A folder of a computer, as the file manager shows it.
	case folder(computer: String, path: String)

	var computer: String {
		switch self {
		case .session(let computer, _, _), .terminal(let computer, _), .agent(let computer, _, _, _), .file(let computer, _, _), .folder(let computer, _): computer
		}
	}

	/// The file or folder it shows, if it is one.
	var path: String? {
		switch self {
		case .file(_, let path, _), .folder(_, let path): path
		default: nil
		}
	}

	/// The agent it shows, if it is one.
	var agent: String? { if case .agent(_, _, _, let agent) = self { agent } else { nil } }
}

/// What is dragged to a part: a row of the sidebar, or a part by its header (from this window or another). The drag
/// carries `token` as its text, so that a part takes only this drag, not one from elsewhere.
struct Dragged {
	let token: String
	let visit: Visit
	/// A part that moves: it leaves its place once it is dropped elsewhere.
	let part: (workspace: Workspace, id: UUID)?
}

/// One part of the window beside the sidebar.
struct Part: Codable, Hashable, Identifiable {
	var id = UUID()
	var item: Item?
	/// A session shows its terminal in place of its conversation.
	var showsTerminal = false
	/// Of a terminal, the pane the user gave the keyboard here, with its process: it keeps it when the part moves.
	var pane: Terminal.Pane.Named?

	/// What it shows, as its history keeps it.
	var visit: Visit { Visit(item: item, showsTerminal: showsTerminal, pane: pane) }
}

/// What a part showed once: Back and Forward go between them, as a browser's tab does.
struct Visit: Codable, Hashable {
	var item: Item?
	var showsTerminal = false
	var pane: Terminal.Pane.Named?
}

/// What a part showed before what it shows now, and what Back left.
struct History: Hashable {
	var back: [Visit] = []
	var forward: [Visit] = []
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

	/// How many parts stand side by side, at most.
	var columns: Int {
		switch self {
		case .part: 1
		case .split(.across, let first, let second, _): first.columns + second.columns
		case .split(.down, let first, let second, _): max(first.columns, second.columns)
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

	/// The sidebar as a window of that width shows it: slim, whatever the user chose, where the full one would leave the
	/// parts too narrow to read.
	func sidebar(in width: Double) -> SidebarLook {
		let beside = 280 * Double(zoomed == nil ? columns : 1) + (inspects ? 240 : 0)
		return sidebar == .full && width < sidebarWidth + beside ? .slim : sidebar
	}

	private(set) var layout: Arrangement {
		didSet {
			// The keyboard and the zoom are always on a part that is there: what the menus act on is what shows as focused.
			if !parts.contains(where: { $0.id == focus }) { focus = parts[0].id }
			if let zoomed, !parts.contains(where: { $0.id == zoomed }) { self.zoomed = nil }
			if columns != layout.columns { columns = layout.columns }
		}
	}
	/// How many parts stand side by side: the window reads this alone, and is not made anew with what the parts show.
	private var columns = 1
	/// The keyboard came to a part: the user is in it.
	var focus: UUID { didSet { wake(focus) } }
	/// Only this part shows, until it is asked for again.
	var zoomed: UUID?
	var sidebar = SidebarLook.full
	var sidebarWidth = 272.0
	/// What the keys move over in the sidebar, shown in the part with the keyboard as it is: looking changes nothing.
	var preview: Item?
	/// Find and go to anything.
	var isFinding = false { didSet { if !isFinding { giveKeyboard() } } }
	/// The panel for what is new is open, for that computer.
	var creating: Creating? { didSet { if creating == nil { giveKeyboard() } } }

	/// What "New" was asked for: on which computer, which kind first, and a folder to begin with.
	struct Creating: Hashable {
		var computer: String
		var kind: NewKind
		var folder: String?
	}
	/// A folder used most that the menu started from the New panel: ⌘1 to ⌘9, with ⌥ to go on with its last conversation.
	struct QuickAsk: Equatable {
		var number: Int
		var continues: Bool
	}
	var quickAsked: QuickAsk?
	/// The row of the sidebar named anew in place.
	var naming: Item?
	/// Each ask gives the keyboard back to the part that has it, after the sidebar or the palette had it: also when
	/// nothing changed in that part, which therefore would not take it by itself.
	private(set) var keyboardAsked = 0
	/// Each ask finds in the history of the terminal with the keyboard.
	var findsInTerminal = 0
	/// Each ask gives the sidebar the keyboard.
	private(set) var sidebarAsked = 0
	/// What a sheet asks for now.
	var asking: Asking?
	/// The session's facts show at the right, until they are hidden again.
	var inspects = false
	/// The files the parts show, as they read them, by part: the menus and the toolbar save, share and open them.
	var reads: [UUID: FileRead] = [:]
	/// The computer whose sessions and terminals the sidebar shows; none shows all of them.
	var sidebarComputer: String?

	/// What shows of each row of the sidebar, in the window, top left first: only the part inside the list's own room, not
	/// what is scrolled under its head or foot. A sideways swipe of two fingers over one moves it.
	@ObservationIgnored var rows: [Item: CGRect] = [:]

	/// The row a swipe that begins here takes: one that shows inside `list`, the room of the list the window draws at
	/// that point, alone at that point, with nothing over the window's content (the palette, a sheet). None elsewhere: a
	/// swipe to the left is Forward there.
	func swipeRow(at point: CGPoint, within list: CGRect) -> Item? {
		guard !isFinding, creating == nil, asking == nil, list.contains(point) else { return nil }
		let hits = rows.filter { $0.value.intersection(list).contains(point) }
		return hits.count == 1 ? hits.first?.key : nil
	}
	/// The row a swipe to the left moves now, and how far, from 0 to 1 of its width.
	var swiped: (item: Item, amount: Double)?
	/// Closes a row with Undo, as the sidebar does: a swipe let go far enough asks it.
	@ObservationIgnored var closesRow: (Item) -> Void = { _ in }

	/// Each ask finds, or goes to the next or the one before, in what the part with the keyboard shows.
	private(set) var finds = 0
	private(set) var find = Find.open

	enum Find { case open, next, previous }

	func ask(_ find: Find) {
		self.find = find
		finds += 1
		if find == .open { findsInTerminal += 1 }
	}
	/// What each part showed, for Back and Forward; it lives as long as the window.
	private(set) var histories: [UUID: History] = [:]
	/// Parts closed in this window, the last one last, for Reopen Closed.
	private(set) var closed: [Visit] = []
	/// What was shown last, newest first, for Open Recent.
	private(set) var recent: [Item] = []
	/// Parts as they were when the app started: their terminals only look, until the user goes into them. A window that
	/// another screen sizes now is not taken back because the app started again.
	private(set) var restored: Set<UUID> = []

	enum Asking: Identifiable, Hashable {
		/// Of a session: its controls, what it changed, its todos.
		case controls(computer: String, pid: Int)
		case changes(computer: String, pid: Int)
		case todos(computer: String, pid: Int)
		/// What is left of the accounts of a computer.
		case usage(computer: String)
		/// Pairing a PC, an ssh host or this Mac, as at the first start.
		case addComputer
		/// The controls of a session, at its list of models.
		case model(computer: String, pid: Int)
		var id: Self { self }
	}

	init() {
		let first = Part()
		layout = .part(first)
		focus = first.id
	}

	var parts: [Part] { layout.parts }
	var focused: Part? { parts.first { $0.id == focus } }

	/// What a part shows now: in the part with the keyboard, what the sidebar's keys look at, without it being opened.
	/// The part, the title, the toolbar, the menus and closing all read it here, so they never act on another.
	func showing(_ part: Part) -> Visit { part.id == focus && preview != nil ? Visit(item: preview) : part.visit }

	/// What the part with the keyboard shows now.
	var showing: Visit? { focused.map { showing($0) } }

	/// What a part draws, as the views that draw it tell, never as a list names it: File > Close ends exactly that.
	struct Drawn {
		/// What one view draws, and which view it is.
		struct Told: Equatable {
			let what: Closing.What
			let view: UUID
		}

		/// The process and conversation of the `Session` on screen, as a conversation or as its terminal.
		var session: Told?
		/// The window and the panes its screens draw.
		var terminal: Told?
	}

	private(set) var drawn: [UUID: Drawn] = [:]

	/// A view of the part draws this now, or nothing. Only the view that told the last word takes it back: a view on its
	/// way out says nothing over the one that came in its place, also when both show the same `Session`, which moved.
	func draws(_ what: Closing.What?, by view: UUID, in part: UUID, at slot: WritableKeyPath<Drawn, Drawn.Told?>) {
		var drawn = drawn[part] ?? Drawn()
		if let what {
			drawn[keyPath: slot] = Drawn.Told(what: what, view: view)
		} else {
			guard drawn[keyPath: slot]?.view == view else { return }
			drawn[keyPath: slot] = nil
		}
		self.drawn[part] = drawn
	}

	/// The user went into the part: what it shows is theirs to size and type into.
	func enter(_ part: UUID) {
		if focus != part { focus = part } else { wake(part) }
	}

	/// A click in the part: on what the sidebar's keys look at it opens that, and goes no further, as it was not open
	/// when it came.
	func click(in part: UUID) {
		if focus == part, let preview { open(preview) } else { enter(part) }
	}

	private func wake(_ part: UUID) {
		if restored.contains(part) { restored.remove(part) }
	}

	/// Opens it in the part with the keyboard, or brings forward the part that shows it already.
	func open(_ item: Item, terminal: Bool = false) {
		preview = nil
		wake(focus)
		if let shown = parts.first(where: { $0.item == item && $0.showsTerminal == terminal }) {
			focus = shown.id
			// Only one part shows: it is the one with the keyboard.
			if zoomed != nil { zoomed = shown.id }
			return
		}
		show(Visit(item: item, showsTerminal: terminal), in: focus)
	}

	/// The part shows that, and what it showed before goes into its history: Back leads there again.
	private func show(_ visit: Visit, in id: UUID) {
		wake(id)
		guard let part = parts.first(where: { $0.id == id }), part.visit != visit else { return }
		var history = histories[id] ?? History()
		if part.item != nil { history.back.append(part.visit) }
		history.forward = []
		histories[id] = history
		if let item = visit.item { recent = [item] + recent.filter { $0 != item }.prefix(9) }
		// The sidebar goes on to the computer of what opens, when it shows one only.
		if let computer = visit.item?.computer, sidebarComputer != nil, sidebarComputer != computer { sidebarComputer = computer }
		change(id) { part in
			var part = part
			(part.item, part.showsTerminal, part.pane) = (visit.item, visit.showsTerminal, visit.pane)
			return .part(part)
		}
	}

	var canGoBack: Bool { canGoBack(in: focus) }
	var canGoForward: Bool { histories[focus]?.forward.isEmpty == false }
	func canGoBack(in id: UUID) -> Bool { histories[id]?.back.isEmpty == false }

	/// The part shows again what it showed before.
	func back(in id: UUID? = nil) { step(id ?? focus, from: \.back, to: \.forward) }

	/// The part with the keyboard shows again what Back left.
	func forward() { step(focus, from: \.forward, to: \.back) }

	private func step(_ id: UUID, from: WritableKeyPath<History, [Visit]>, to: WritableKeyPath<History, [Visit]>) {
		guard var history = histories[id], let visit = history[keyPath: from].popLast(), let part = parts.first(where: { $0.id == id }) else { return }
		preview = nil
		wake(id)
		history[keyPath: to].append(part.visit)
		histories[id] = history
		change(id) { part in
			var part = part
			(part.item, part.showsTerminal, part.pane) = (visit.item, visit.showsTerminal, visit.pane)
			return .part(part)
		}
	}

	/// What a request started is opened where it was asked for, and only while that part still shows what it showed
	/// then: an answer that comes late replaces nothing the user has moved on to.
	func open(_ item: Item, in part: UUID, replacing old: Item?) {
		guard let target = parts.first(where: { $0.id == part }), target.item == old else { return }
		show(Visit(item: item), in: part)
	}

	/// A file or folder opens beside what the user reads: in the part that shows this computer's files already, which
	/// keeps what it showed for Back, or else in a new part to the right.
	func openAside(_ item: Item) {
		preview = nil
		if let shown = parts.first(where: { $0.item?.path != nil && $0.item?.computer == item.computer }) {
			focus = shown.id
			if zoomed != nil { zoomed = shown.id }
			show(Visit(item: item), in: shown.id)
			return
		}
		if focused?.item == nil {
			show(Visit(item: item), in: focus)
			return
		}
		split(.across)
		show(Visit(item: item), in: focus)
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
		if focused.item != nil { closed.append(focused.visit) }
		histories[focused.id] = nil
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

	var canReopen: Bool { !closed.isEmpty }

	/// The part closed last comes back beside the one with the keyboard, with what it showed.
	func reopenClosed() {
		guard let visit = closed.popLast() else { return }
		split(.across)
		show(visit, in: focus)
	}

	/// What was dropped on a part: on an edge, a new part on that side shows it; in the middle, the part shows it. False
	/// when the part is gone meanwhile, and nothing was placed.
	@discardableResult func place(_ visit: Visit, at id: UUID, on side: Side?) -> Bool {
		guard parts.contains(where: { $0.id == id }) else { return false }
		guard let side else {
			enter(id)
			show(visit, in: id)
			return true
		}
		let new = Part()
		let axis: Arrangement.Axis = side == .left || side == .right ? .across : .down
		change(id) { old in side == .left || side == .up ? .split(axis, .part(new), .part(old), share: 0.5) : .split(axis, .part(old), .part(new), share: 0.5) }
		zoomed = nil
		focus = new.id
		show(visit, in: new.id)
		return true
	}

	/// A part dragged here from its place, in this window or another: it shows here, and leaves its old place only once
	/// it is here and if it still shows what was dragged.
	func move(_ visit: Visit, from source: (workspace: Workspace, id: UUID), to id: UUID, on side: Side?) {
		// Onto itself: nothing moves.
		guard source.workspace !== self || source.id != id else { return }
		let stillShows = source.workspace.parts.first { $0.id == source.id }.map { $0.item == visit.item && $0.showsTerminal == visit.showsTerminal } ?? false
		if place(visit, at: id, on: side), stillShows { source.workspace.remove(source.id) }
	}

	/// The pane of a terminal the user gave the keyboard in a part: kept with it, also when it moves.
	func choose(_ pane: Terminal.Pane.Named?, in id: UUID) {
		guard let part = parts.first(where: { $0.id == id }), part.pane != pane else { return }
		change(id) { part in
			var part = part
			part.pane = pane
			return .part(part)
		}
	}

	/// A part leaves its place, as it moves elsewhere: nothing of it is closed, and its room goes to the others.
	func remove(_ id: UUID) {
		histories[id] = nil
		restored.remove(id)
		change(id) { _ in nil }
		if zoomed == id { zoomed = nil }
	}

	/// The parts in one of the usual shapes: the part with the keyboard first, then the others in their order, and new
	/// empty ones where there are too few. What does not fit any more can be reopened (⇧⌘T).
	func arrange(_ shape: Shape) {
		var kept = (focused.map { [$0] } ?? []) + parts.filter { $0.id != focus }
		while kept.count < shape.count { kept.append(Part()) }
		for extra in kept.dropFirst(shape.count) {
			if extra.item != nil { closed.append(extra.visit) }
			histories[extra.id] = nil
		}
		let p = kept.prefix(shape.count).map { Arrangement.part($0) }
		zoomed = nil
		layout = switch shape {
		case .one: p[0]
		case .two: .split(.across, p[0], p[1], share: 0.5)
		case .twoStacked: .split(.down, p[0], p[1], share: 0.5)
		case .three: .split(.across, p[0], .split(.across, p[1], p[2], share: 0.5), share: 1.0 / 3)
		case .four: .split(.across, .split(.down, p[0], p[2], share: 0.5), .split(.down, p[1], p[3], share: 0.5), share: 0.5)
		}
	}

	enum Shape: CaseIterable {
		case one, two, twoStacked, three, four

		var count: Int {
			switch self {
			case .one: 1
			case .two, .twoStacked: 2
			case .three: 3
			case .four: 4
			}
		}

		var name: String {
			switch self {
			case .one: "One Part"
			case .two: "Two Side by Side"
			case .twoStacked: "Two Stacked"
			case .three: "Three Side by Side"
			case .four: "Four"
			}
		}

		/// A small picture of it.
		var symbol: String {
			switch self {
			case .one: "rectangle"
			case .two: "rectangle.split.2x1"
			case .twoStacked: "rectangle.split.1x2"
			case .three: "rectangle.split.3x1"
			case .four: "square.split.2x2"
			}
		}
	}

	func toggleZoom() { zoomed = zoomed == nil && parts.count > 1 ? focus : nil }

	/// The session in the part with the keyboard shows its terminal, or its conversation again.
	/// Of what the part shows: a previewed session opens with it.
	func toggleTerminal() {
		guard let part = focused, let visit = showing, case .session = visit.item else { return }
		preview = nil
		show(Visit(item: visit.item, showsTerminal: !visit.showsTerminal), in: part.id)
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
		let here = showing?.item.flatMap { item in all.firstIndex { $0.matches(item) } }
		open(all[here.map { ($0 + by + all.count) % all.count } ?? (by > 0 ? 0 : all.count - 1)].item)
	}
	func toggleSlimSidebar() { sidebar = sidebar == .slim ? .full : .slim }

	/// What a part shows turned out to be another, as a file that is a folder: it shows that in its place, with no step
	/// for Back.
	func becomes(_ old: Item, _ new: Item) {
		for part in parts where part.item == old {
			change(part.id) { part in
				var part = part
				part.item = new
				return .part(part)
			}
		}
	}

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
		var sidebarComputer: String?
	}

	var saved: Saved { Saved(layout: layout, focus: focus, zoomed: zoomed, sidebar: sidebar, sidebarWidth: sidebarWidth, sidebarComputer: sidebarComputer) }

	/// The computers the sidebar shows: the one chosen, or all of them.
	func computers(in desk: Desk) -> [Computer] { sidebarComputer.flatMap { desk.computer($0) }.map { [$0] } ?? desk.computers }

	func restore(_ saved: Saved) {
		focus = saved.focus
		zoomed = saved.zoomed
		layout = saved.layout
		restored = Set(layout.parts.map(\.id))
		sidebar = saved.sidebar
		sidebarWidth = saved.sidebarWidth
		sidebarComputer = saved.sidebarComputer
	}
}

extension CGRect {
	fileprivate func distance(to point: CGPoint) -> CGFloat { hypot(midX - point.x, midY - point.y) }
}
