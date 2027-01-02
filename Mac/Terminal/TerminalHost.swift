import AppKit
import OmpKit
import SwiftUI

/// The panes of a tmux window in AppKit views: each drawn by its own `ScreenView`, placed where tmux's layout puts it. Of
/// a window larger than the part, the part shows the pane with the keyboard.
struct TerminalHost: NSViewRepresentable {
	/// What the window of panes tells the SwiftUI around it, and what it is asked to do.
	@MainActor @Observable final class Model {
		fileprivate weak var view: TerminalWindowView?
		var found = 0
		/// Why the pane with the keyboard ended.
		var ended: String?
		/// Another screen gave the window its size; this one only looks.
		var onlyLooks = false
		/// The screen with the keyboard shows the program as it is now; until then what is typed waits.
		var isShown = false
		var keyboardPane: Terminal.Pane?
		/// The panes its screens draw, each with its process: what File > Close Terminal ends. None while a pane is ended,
		/// or opened and without the first picture of that opening yet: until then it still shows the lines of the one
		/// before, of a process that may be gone.
		var drawn: [Terminal.Pane.Named] = []
		/// Each time something typed could not be sent.
		var refused = 0
		/// Each time something typed did not arrive.
		var lost = 0
		/// Each time the terminal's own menu asked for its find bar.
		var findAsked = 0
		/// A pane took the keyboard.
		@ObservationIgnored var tookKeyboard: @MainActor () -> Void = {}
		/// One only looked at was clicked.
		@ObservationIgnored var wokeByClick: @MainActor () -> Void = {}

		func find(_ text: String) { found = view?.find(text) ?? 0 }
		func zoom(_ pane: Terminal.Pane) { view?.zoom(pane.id) }
		func scrollMode(_ pane: Terminal.Pane) { view?.scrollMode(pane.id) }
		func takeSize() { view?.takeSize() }
		func reopen() { view?.reopen() }
		/// The keyboard goes to another pane, as the user's tmux key for it says.
		func go(_ way: KeyPane, from pane: Terminal.Pane) { view?.go(way, from: pane.id) }
	}

	let computer: Computer
	let terminal: Terminal
	let first: Terminal.Pane
	let isFocused: Bool
	/// The window takes the size of the part; otherwise it is only looked at.
	let sizes: Bool
	let state: Model
	let size: CGFloat
	/// Changes when the part is to take the keyboard back: the pane with it becomes the first responder again.
	let asked: Int
	/// Takes what was typed in the pane of a screen; false when it could not be sent.
	let keys: (ScreenInput, Screen) -> Bool

	func makeNSView(context _: Context) -> TerminalWindowView {
		let view = TerminalWindowView(remote: computer.remote, state: state, sizes: sizes)
		state.view = view
		return view
	}

	func updateNSView(_ view: TerminalWindowView, context _: Context) {
		// Colors come from the theme, and are drawn again when it changes.
		_ = (Look.shared.darkTheme.name, Look.shared.lightTheme.name)
		view.update(terminal: terminal, first: first, isFocused: isFocused, size: size, asked: asked, keys: keys)
	}

	static func dismantleNSView(_ view: TerminalWindowView, coordinator _: ()) { view.closeAll() }
}

final class TerminalWindowView: NSView {
	/// The room inside the padding: it cuts off what does not show of a window larger than it.
	private final class Room: NSView {
		override var isFlipped: Bool { true }
	}

	private let remote: Remote
	private weak var state: TerminalHost.Model?
	private var terminal: Terminal?
	private var panes: [String: (screen: Screen, view: ScreenView)] = [:]
	/// The pane whose view gives the window its size.
	private var sizing: String?
	/// The pane that has the keyboard: the app's own choice, which only the user moves.
	private var choice = PaneKeyboard()
	private var keyboard: String? { choice.pane }
	private var zoomed: String?
	/// Where each pane showed at the last layout, in cells of the window.
	private var places: [String: TmuxLayout.Cell] = [:]
	/// The first cell of the window the room shows.
	private var shown = (x: 0, y: 0)
	private var isActive = false
	private var asked = 0
	private var fontSize: CGFloat = 13
	private var keys: ((ScreenInput, Screen) -> Bool)?
	private let sizes: Bool
	private let room = Room()
	/// The edge of the pane with the keyboard, among several.
	private let edge = CALayer()

	static let padding = CGSize(width: 12, height: 8)

	init(remote: Remote, state: TerminalHost.Model, sizes: Bool) {
		self.remote = remote
		self.state = state
		self.sizes = sizes
		super.init(frame: .zero)
		// It draws no picture of its own: its layer has the color of the ground, and the edge is a layer above the panes.
		wantsLayer = true
		room.clipsToBounds = true
		addSubview(room)
		edge.borderWidth = 1
		edge.isHidden = true
		edge.zPosition = 1
		edge.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull(), "borderColor": NSNull()]
	}

	@available(*, unavailable) required init?(coder _: NSCoder) { nil }

	override var isFlipped: Bool { true }
	override var wantsUpdateLayer: Bool { true }

	override func makeBackingLayer() -> CALayer {
		let layer = super.makeBackingLayer()
		layer.addSublayer(edge)
		return layer
	}

	override func updateLayer() {
		layer?.backgroundColor = TerminalColors.background.cgColor
		edge.borderColor = NSColor(Color.accent.opacity(0.7)).cgColor
	}

	func update(terminal: Terminal, first: Terminal.Pane, isFocused: Bool, size: CGFloat, asked: Int, keys: @escaping (ScreenInput, Screen) -> Bool) {
		self.keys = keys
		let before = self.terminal
		let (keyboardBefore, wasFocused, askedBefore) = (keyboard, isActive, self.asked)
		self.asked = asked
		self.terminal = terminal
		// Before panes are added: one gives the window its size only in the part the user is in. One put back at launch, or
		// in another part, only looks until the user goes there.
		isActive = isFocused
		// The list moves the keyboard only from a pane that is gone.
		choice.update(terminal, first: first.id)
		// Another part has the keyboard now: what is typed goes there, not on into a pane of this one.
		if wasFocused, !isFocused, let responder = window?.firstResponder as? ScreenView, panes.values.contains(where: { $0.view === responder }) {
			window?.makeFirstResponder(nil)
		}
		for pane in terminal.panes {
			if let entry = panes[pane.id] {
				// It runs something else now: the view shows that, once the list knows it.
				if entry.screen.pane.pid != pane.pid, entry.screen.ended != nil { entry.screen.reopen(pane) }
				continue
			}
			add(pane)
		}
		for (id, entry) in panes where !terminal.panes.contains(where: { $0.id == id }) {
			entry.screen.close()
			entry.view.removeFromSuperview()
			panes[id] = nil
		}
		if sizing.map({ panes[$0] == nil }) ?? true { sizing = keyboard }
		unzoomAway()
		for entry in panes.values { entry.view.fontSize = size }
		fontSize = size
		for (id, entry) in panes { entry.view.isActive = isFocused && id == keyboard }
		// It takes the keyboard when it is given to it, not at every update: the find bar beside it keeps what it has.
		let isGiven = !wasFocused || asked != askedBefore || keyboard != keyboardBefore
		if isFocused, isGiven, let keyboard, let view = panes[keyboard]?.view, window?.firstResponder !== view { window?.makeFirstResponder(view) }
		if before?.layout != terminal.layout || before == nil || keyboard != keyboardBefore { needsLayout = true }
		for entry in panes.values { entry.view.needsDisplay = true }
		needsDisplay = true
		placeEdge()
		report()
	}

	/// The first update can come before the window: the pane with the keyboard takes it once there is one.
	override func viewDidMoveToWindow() {
		super.viewDidMoveToWindow()
		if isActive, let keyboard, let view = panes[keyboard]?.view { window?.makeFirstResponder(view) }
	}

	private func add(_ pane: Terminal.Pane) {
		let screen = Screen(pane, in: remote, sizes: sizes && isActive && pane.id == keyboard)
		let view = ScreenView()
		view.fontSize = fontSize
		view.screen = screen
		view.keys = { [weak self] input in self?.keys?(input, screen) ?? false }
		view.focused = { [weak self] in self?.focus(pane.id) }
		view.clicked = { [weak self] in
			guard let self else { return }
			if sizes { takeSize() } else { state?.wokeByClick() }
		}
		view.stepped = { [weak self] in self?.stepped(screen) }
		view.refused = { [weak self] in self?.state?.refused += 1 }
		view.asksFind = { [weak self] in self?.state?.findAsked += 1 }
		view.takesInput = sizes
		// Only a program that is open here and shows writes to the clipboard: not one only looked at, nor one a zoom hides.
		screen.onClip = { [weak view] text in if let view, view.takesInput, !view.isHiddenOrHasHiddenAncestor { Platform.copy(text) } }
		screen.onLost = { [weak self] in self?.state?.lost += 1 }
		room.addSubview(view)
		panes[pane.id] = (screen, view)
		needsLayout = true
	}

	override func layout() {
		super.layout()
		room.frame = bounds.insetBy(dx: Self.padding.width, dy: Self.padding.height)
		guard let cell = panes.values.first?.view.cell else { return }
		let fit = ScreenView.fitting(room.bounds.size, cell: cell)
		// The pane with the keyboard gives the window its size; the others only look.
		for entry in panes.values where entry.screen.view == nil && entry.screen.ended == nil { entry.screen.open(columns: fit.columns, rows: fit.rows) }
		if let sizing, let screen = panes[sizing]?.screen, screen.sizes { screen.resize(columns: fit.columns, rows: fit.rows) }
		places = place(fit)
		shown = pan(places, fit)
		for (id, entry) in panes {
			guard let place = places[id] else {
				entry.view.isHidden = true
				continue
			}
			entry.view.isHidden = false
			var frame = CGRect(x: CGFloat(place.x - shown.x) * cell.width, y: CGFloat(place.y - shown.y) * cell.height, width: CGFloat(place.width) * cell.width, height: CGFloat(place.height) * cell.height)
			// One alone fills the room to its edges, also past the last whole cell.
			if id == alone { frame.size = CGSize(width: max(frame.width, room.bounds.width), height: max(frame.height, room.bounds.height)) }
			entry.view.frame = frame
			// Its own cells, as wide as they are together, are whole ones but for a rounding.
			let seen = ScreenView.fitting(frame.intersection(room.bounds).insetBy(dx: -0.25, dy: -0.25).size, cell: cell)
			entry.screen.hasRoom(columns: seen.columns, rows: seen.rows)
		}
		placeEdge()
		report()
	}

	/// The pane that shows alone: one zoomed here, or the only one.
	private var alone: String? { zoomed ?? (panes.count == 1 ? panes.keys.first : nil) }

	/// Where each pane that shows is in the window, in cells: where tmux lays it out, or, alone, from the corner and at least
	/// as large as the room.
	private func place(_ fit: (columns: Int, rows: Int)) -> [String: TmuxLayout.Cell] {
		let tmux = terminal.flatMap { TmuxLayout($0.layout) }
		var places: [String: TmuxLayout.Cell] = [:]
		for (id, entry) in panes {
			if let alone {
				if id == alone { places[id] = TmuxLayout.Cell(x: 0, y: 0, width: max(fit.columns, entry.screen.columns), height: max(fit.rows, entry.screen.rows)) }
			} else {
				places[id] = tmux?.place(of: id) ?? TmuxLayout.Cell(x: 0, y: 0, width: fit.columns, height: fit.rows)
			}
		}
		return places
	}

	/// The first cell the room shows: all of the pane with the keyboard where it fits, otherwise the part with its cursor.
	private func pan(_ places: [String: TmuxLayout.Cell], _ fit: (columns: Int, rows: Int)) -> (x: Int, y: Int) {
		guard let keyboard, let place = places[keyboard] else { return (0, 0) }
		let whole = places.values.reduce((columns: 0, rows: 0)) { (columns: max($0.columns, $1.x + $1.width), rows: max($0.rows, $1.y + $1.height)) }
		let cursor = panes[keyboard]?.screen.cursor
		return (
			TmuxLayout.shown(from: shown.x, room: fit.columns, whole: whole.columns, pane: place.x..<(place.x + place.width), cursor: cursor.map { place.x + $0.x }),
			TmuxLayout.shown(from: shown.y, room: fit.rows, whole: whole.rows, pane: place.y..<(place.y + place.height), cursor: cursor.map { place.y + $0.y })
		)
	}

	/// A pane showed a step: the room follows the cursor of the one with the keyboard, and the size of one alone.
	private func stepped(_ screen: Screen) {
		report()
		guard screen.pane.id == keyboard || screen.pane.id == alone, let cell = panes.values.first?.view.cell else { return }
		let fit = ScreenView.fitting(room.bounds.size, cell: cell)
		let now = place(fit)
		if now != places || pan(now, fit) != shown { needsLayout = true }
	}

	/// The edge around the pane with the keyboard, where several show.
	private func placeEdge() {
		guard panes.count > 1, zoomed == nil, isActive, let keyboard, let view = panes[keyboard]?.view else {
			edge.isHidden = true
			return
		}
		let around = CGFloat(3)
		let frame = room.convert(view.frame, to: self).insetBy(dx: -around, dy: -around).intersection(room.frame.insetBy(dx: -around, dy: -around))
		// A pane that the room does not show has no edge.
		guard !frame.isEmpty else {
			edge.isHidden = true
			return
		}
		edge.frame = convertToLayer(frame)
		edge.isHidden = false
	}

	override func viewDidChangeEffectiveAppearance() {
		super.viewDidChangeEffectiveAppearance()
		needsDisplay = true
		for entry in panes.values { entry.view.needsDisplay = true }
	}

	/// The user gave a pane the keyboard, by a click: here alone, as the pane keys do. tmux's active pane stays where it
	/// is, so the PC's list has nothing to pull the keyboard back to.
	private func focus(_ id: String) {
		state?.tookKeyboard()
		// The view becomes the first responder by this click already.
		give(id, takesResponder: false)
	}

	/// The keyboard goes to another pane, by the user's key for it.
	func go(_ way: KeyPane, from id: String) {
		guard let terminal, let next = choice.pane(way, from: id, in: terminal) else { return }
		give(next, takesResponder: true)
	}

	/// The keyboard goes to that pane, here alone.
	private func give(_ id: String, takesResponder: Bool) {
		guard let terminal, let view = panes[id]?.view, choice.give(id, in: terminal) else { return }
		for (other, entry) in panes { entry.view.isActive = isActive && other == id }
		if takesResponder, isActive, window?.firstResponder !== view { window?.makeFirstResponder(view) }
		unzoomAway()
		needsLayout = true
		report()
	}

	/// A pane zoomed here shows alone while it has the keyboard; once another has it, or it is gone, all show again.
	private func unzoomAway() {
		guard let zoomed, zoomed != keyboard || panes[zoomed] == nil else { return }
		self.zoomed = nil
		needsLayout = true
	}

	/// Tells the SwiftUI around it what changed.
	private func report() {
		guard let state else { return }
		let screen = keyboard.flatMap { panes[$0]?.screen }
		if state.ended != screen?.ended { state.ended = screen?.ended }
		let isShown = screen?.hasShown ?? false
		if state.isShown != isShown { state.isShown = isShown }
		// Only a window of one pane takes the size of a screen; one of several keeps its own.
		let looks = panes.count == 1 && (sizing.flatMap { panes[$0]?.screen }.map { !$0.sizes && $0.hasShown } ?? false)
		if state.onlyLooks != looks { state.onlyLooks = looks }
		if state.keyboardPane != screen?.pane { state.keyboardPane = screen?.pane }
		let isDrawn = panes.values.allSatisfy { $0.screen.hasShown && $0.screen.ended == nil }
		let drawn = isDrawn ? panes.values.map(\.screen.pane.named).sorted { $0.id < $1.id } : []
		if state.drawn != drawn { state.drawn = drawn }
	}

	func find(_ text: String) -> Int { keyboard.flatMap { panes[$0]?.view.find(text) } ?? 0 }

	func zoom(_ id: String) {
		zoomed = zoomed == nil ? id : nil
		needsLayout = true
	}

	func scrollMode(_ id: String) { panes[id]?.view.isScrolling = true }

	/// The window takes the size of this part again, as the user asked: a window of one pane, not one only looked at.
	func takeSize() {
		guard sizes, panes.count == 1, let sizing, let screen = panes[sizing]?.screen, !screen.sizes else { return }
		screen.takeSize()
		needsLayout = true
	}

	func reopen() {
		guard let keyboard, let entry = panes[keyboard] else { return }
		entry.screen.reopen(terminal?.panes.first { $0.id == keyboard })
		report()
	}

	func closeAll() {
		for entry in panes.values { entry.screen.close() }
		panes = [:]
	}
}
