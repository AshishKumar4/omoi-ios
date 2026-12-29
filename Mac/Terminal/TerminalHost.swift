import AppKit
import OmpKit
import SwiftUI

/// The panes of a tmux window in AppKit views: each drawn by its own `ScreenView`, placed where tmux's layout puts it.
struct TerminalHost: NSViewRepresentable {
	/// What the window of panes tells the SwiftUI around it, and what it is asked to do.
	@MainActor @Observable final class Model {
		fileprivate weak var view: TerminalWindowView?
		var found = 0
		/// Why the pane with the keyboard ended.
		var ended: String?
		/// Another screen gave the window its size; this one only looks.
		var onlyLooks = false
		/// The screen with the keyboard shows the program as it is now; until then nothing typed goes anywhere.
		var isShown = false
		var keyboardPane: Terminal.Pane?
		/// Each time something typed could not be sent.
		var refused = 0
		/// A pane took the keyboard.
		var tookKeyboard: @MainActor () -> Void = {}

		func find(_ text: String) { found = view?.find(text) ?? 0 }
		func zoom(_ pane: Terminal.Pane) { view?.zoom(pane.id) }
		func scrollMode(_ pane: Terminal.Pane) { view?.scrollMode(pane.id) }
		func takeSize() { view?.takeSize() }
		func reopen() { view?.reopen() }
		func send(_ input: ScreenInput, to pane: Terminal.Pane) { view?.send(input, to: pane.id) }
		/// The screen of a pane shown here.
		func screen(of pane: Terminal.Pane) -> Screen? { view?.screen(pane.id) }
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
	let keys: (ScreenInput, Terminal.Pane) -> Bool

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
	private let remote: Remote
	private weak var state: TerminalHost.Model?
	private var terminal: Terminal?
	private var panes: [String: (screen: Screen, view: ScreenView)] = [:]
	/// The pane whose view gives the window its size.
	private var sizing: String?
	/// The pane that has the keyboard.
	private var keyboard: String?
	private var zoomed: String?
	private var isActive = false
	private var asked = 0
	private var fontSize: CGFloat = 13
	private var keys: ((ScreenInput, Terminal.Pane) -> Bool)?
	private let sizes: Bool

	static let padding = CGSize(width: 12, height: 8)

	init(remote: Remote, state: TerminalHost.Model, sizes: Bool) {
		self.remote = remote
		self.state = state
		self.sizes = sizes
		super.init(frame: .zero)
	}

	@available(*, unavailable) required init?(coder _: NSCoder) { nil }

	override var isFlipped: Bool { true }

	func update(terminal: Terminal, first: Terminal.Pane, isFocused: Bool, size: CGFloat, asked: Int, keys: @escaping (ScreenInput, Terminal.Pane) -> Bool) {
		self.keys = keys
		let before = self.terminal
		let (keyboardBefore, wasFocused, askedBefore) = (keyboard, isActive, self.asked)
		self.asked = asked
		self.terminal = terminal
		if keyboard.map({ id in !terminal.panes.contains { $0.id == id } }) ?? true {
			keyboard = terminal.panes.contains { $0.id == first.id } ? first.id : terminal.activePane?.id
		} else if let before, let active = terminal.activePane?.id, active != before.activePane?.id {
			// tmux moved its active pane, after a split or the user's keys for it: the keyboard goes along, as in tmux.
			keyboard = active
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
		for entry in panes.values { entry.view.fontSize = size }
		fontSize = size
		isActive = isFocused
		for (id, entry) in panes { entry.view.isActive = isFocused && id == keyboard }
		// It takes the keyboard when it is given to it, not at every update: the find bar beside it keeps what it has.
		let isGiven = !wasFocused || asked != askedBefore || keyboard != keyboardBefore
		if isFocused, isGiven, let keyboard, let view = panes[keyboard]?.view, window?.firstResponder !== view { window?.makeFirstResponder(view) }
		if before?.layout != terminal.layout || before == nil { needsLayout = true }
		for entry in panes.values { entry.view.needsDisplay = true }
		needsDisplay = true
		report()
	}

	/// The first update can come before the window: the pane with the keyboard takes it once there is one.
	override func viewDidMoveToWindow() {
		super.viewDidMoveToWindow()
		if isActive, let keyboard, let view = panes[keyboard]?.view { window?.makeFirstResponder(view) }
	}

	private func add(_ pane: Terminal.Pane) {
		let screen = Screen(pane, in: remote, sizes: sizes && pane.id == keyboard)
		let view = ScreenView()
		view.fontSize = fontSize
		view.screen = screen
		view.keys = { [weak self] input in self?.keys?(input, screen.pane) ?? false }
		view.focused = { [weak self] in self?.focus(pane.id) }
		view.stepped = { [weak self] in self?.report() }
		view.refused = { [weak self] in self?.state?.refused += 1 }
		view.takesInput = sizes
		// Only a program that is open here, not one only looked at, writes to the clipboard.
		screen.onClip = { [weak view] text in if view?.takesInput == true { Platform.copy(text) } }
		addSubview(view)
		panes[pane.id] = (screen, view)
		needsLayout = true
	}

	override func layout() {
		super.layout()
		guard let terminal, let anyView = panes.values.first?.view else { return }
		let room = bounds.insetBy(dx: Self.padding.width, dy: Self.padding.height)
		let cell = anyView.cell
		let fit = ScreenView.fitting(room.size, cell: cell)
		// The pane with the keyboard gives the window its size; the others only look.
		for entry in panes.values where entry.screen.view == nil && entry.screen.ended == nil { entry.screen.open(columns: fit.columns, rows: fit.rows) }
		if let sizing, let screen = panes[sizing]?.screen, screen.sizes { screen.resize(columns: fit.columns, rows: fit.rows) }
		let tmux = TmuxLayout(terminal.layout)
		for (id, entry) in panes {
			if let zoomed {
				entry.view.isHidden = id != zoomed
				if id == zoomed { entry.view.frame = room }
				continue
			}
			entry.view.isHidden = false
			// `default.4242@3%7` is pane 7 of the layout.
			guard panes.count > 1, let tmux, let number = id.split(separator: "%").last.flatMap({ Int($0) }), let place = tmux.panes[number] else {
				entry.view.frame = room
				continue
			}
			entry.view.frame = CGRect(x: room.minX + CGFloat(place.x) * cell.width, y: room.minY + CGFloat(place.y) * cell.height, width: CGFloat(place.width) * cell.width, height: CGFloat(place.height) * cell.height)
		}
		report()
	}

	override func draw(_ dirty: CGRect) {
		TerminalColors.background.setFill()
		dirty.fill()
		// Among several panes, the one with the keyboard has an edge in the accent color.
		guard panes.count > 1, zoomed == nil, isActive, let keyboard, let view = panes[keyboard]?.view else { return }
		NSColor(Color.accent.opacity(0.7)).setStroke()
		NSBezierPath(rect: view.frame.insetBy(dx: -2.5, dy: -2.5)).stroke()
	}

	override func viewDidChangeEffectiveAppearance() {
		super.viewDidChangeEffectiveAppearance()
		needsDisplay = true
		for entry in panes.values { entry.view.needsDisplay = true }
	}

	private func focus(_ id: String) {
		state?.tookKeyboard()
		guard id != keyboard, let terminal, let pane = terminal.panes.first(where: { $0.id == id }) else { return }
		keyboard = id
		for (other, entry) in panes { entry.view.isActive = isActive && other == id }
		needsDisplay = true
		// tmux makes it the active pane too, as a click does there.
		Task { _ = try? await remote.ask(.command("select-pane", on: pane)) }
		report()
	}

	/// Tells the SwiftUI around it what changed.
	private func report() {
		guard let state else { return }
		let screen = keyboard.flatMap { panes[$0]?.screen }
		if state.ended != screen?.ended { state.ended = screen?.ended }
		let shown = screen?.hasShown ?? false
		if state.isShown != shown { state.isShown = shown }
		let looks = sizing.flatMap { panes[$0]?.screen }.map { !$0.sizes && $0.hasShown } ?? false
		if state.onlyLooks != looks { state.onlyLooks = looks }
		if state.keyboardPane != screen?.pane { state.keyboardPane = screen?.pane }
	}

	func find(_ text: String) -> Int { keyboard.flatMap { panes[$0]?.view.find(text) } ?? 0 }

	func zoom(_ id: String) {
		zoomed = zoomed == nil ? id : nil
		needsLayout = true
		needsDisplay = true
	}

	func scrollMode(_ id: String) { panes[id]?.view.isScrolling = true }

	func takeSize() {
		guard let sizing, let screen = panes[sizing]?.screen, !screen.sizes else { return }
		screen.takeSize()
		needsLayout = true
	}

	func reopen() {
		guard let keyboard, let entry = panes[keyboard] else { return }
		entry.screen.reopen(terminal?.panes.first { $0.id == keyboard })
	}

	func screen(_ id: String) -> Screen? { panes[id]?.screen }

	func send(_ input: ScreenInput, to id: String) { if panes[id]?.screen.send([input]) != true { state?.refused += 1 } }

	func closeAll() {
		for entry in panes.values { entry.screen.close() }
		panes = [:]
	}
}
