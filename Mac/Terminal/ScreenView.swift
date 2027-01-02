import AppKit
import CoreText
import OmpKit
import SwiftUI

/// A screen drawn with the shared painter: its history above, the selection, the cursor. It takes the keys, the mouse
/// and the pasteboard for the program in its pane.
final class ScreenView: NSView, NSTextInputClient {
	typealias Spot = Screen.Spot

	var screen: Screen? {
		didSet {
			oldValue?.onChange = nil
			screen?.onChange = { [weak self] in self?.changed($0) }
			needsDisplay = true
		}
	}
	/// The part has the keyboard: the cursor is solid.
	var isActive = false { didSet { if isActive != oldValue { needsDisplay = true } } }
	/// What a key does before the program gets it: the user's tmux prefix and its table.
	var keys: ((ScreenInput) -> Bool)?
	/// It took the keyboard.
	var focused: (() -> Void)?
	/// The user clicked it.
	var clicked: (() -> Void)?
	/// A step was drawn.
	var stepped: (() -> Void)?
	/// What was typed could not be sent: the computer is not reached.
	var refused: (() -> Void)?
	/// The keys move through the history, as in tmux's copy mode, until q or Escape.
	var isScrolling = false
	/// What is only looked at takes no keys, no clicks and no clipboard of its program.
	var takesInput = true
	/// The mouse goes to the program once its picture shows, while the computer is reached.
	private var isLive: Bool { takesInput && screen?.takesInput == true }
	/// The text of the selection as it was seen when it was made: what is copied is what was selected.
	private var selected: String?
	/// Lines scrolled back from the live screen; none follows the program.
	private(set) var back = 0
	private var selection: (from: Spot, to: Spot)?
	private var marked = ""
	private var wheel: CGFloat = 0
	/// Where a word or line selection began, to grow it from there.
	private var anchor: (Spot, Int)?
	private var found: [Spot: Int] = [:]
	/// The line the cursor was drawn on.
	private var cursorLine: Int?
	private let painter = ScreenPainter(size: 13)

	/// A view is asked to draw beside itself too, since macOS 14: its ground would lie over the pane next to it.
	override init(frame: NSRect) {
		super.init(frame: frame)
		clipsToBounds = true
	}

	@available(*, unavailable) required init?(coder _: NSCoder) { nil }

	override var isFlipped: Bool { true }
	override var acceptsFirstResponder: Bool { true }
	override var isOpaque: Bool { true }

	var fontSize: CGFloat {
		get { painter.size }
		set {
			guard newValue != painter.size else { return }
			painter.size = newValue
			needsDisplay = true
		}
	}

	var cell: CGSize { painter.cell }

	/// How many columns and rows fit in a size.
	static func fitting(_ size: CGSize, cell: CGSize) -> (columns: Int, rows: Int) {
		(max(2, Int(size.width / cell.width)), max(1, Int(size.height / cell.height)))
	}

	// MARK: What shows

	/// The number of the line at the top of the view.
	private var firstShown: Int {
		guard let screen else { return 0 }
		let visible = Self.fitting(bounds.size, cell: cell).rows
		// A screen taller than the view shows the part with the cursor.
		let crop = max(0, screen.rows - visible)
		let lift = min(crop, max(0, (screen.cursor?.y ?? 0) - visible + 1))
		return screen.top + lift - back
	}

	private func changed(_ change: Screen.Change) {
		guard let screen else { return }
		// What the reader looks at in the history stays where it is while the program goes on.
		if back > 0, change.scrolled > 0, screen.modes.alternate != true { back = min(back + change.scrolled, screen.top - screen.first) }
		if change.all || change.scrolled > 0 || back > 0 {
			needsDisplay = true
		} else {
			for row in change.rows { setNeedsDisplay(rowRect(screen.top + row)) }
			// The cursor moves without its rows changing: where it was, and where it is.
			if let cursorLine { setNeedsDisplay(rowRect(cursorLine)) }
			if let cursor = screen.cursor { setNeedsDisplay(rowRect(screen.top + cursor.y)) }
		}
		NSAccessibility.post(element: self, notification: .valueChanged)
		stepped?()
	}

	private func rowRect(_ number: Int) -> CGRect {
		CGRect(x: 0, y: CGFloat(number - firstShown) * cell.height, width: bounds.width, height: cell.height)
	}

	// MARK: Drawing

	override func draw(_ dirty: CGRect) {
		guard let context = NSGraphicsContext.current?.cgContext else { return }
		context.setFillColor(TerminalColors.background.cgColor)
		context.fill(dirty)
		guard let screen else { return }
		// Whole is all that shows: of a pane larger than the part, only some does.
		painter.begin(whole: dirty.contains(visibleRect))
		if screen.columns == 0, let before = screen.before { return painter.draw(before, rows: Self.fitting(bounds.size, cell: cell).rows, in: context) }
		let first = firstShown
		let visible = Self.fitting(bounds.size, cell: cell).rows + 1
		var missing: Int?
		for index in 0..<visible {
			let number = first + index
			let rect = rowRect(number)
			guard rect.intersects(dirty) else { continue }
			if let line = screen.line(number) {
				painter.draw(line, styles: screen.styles, at: rect.minY, in: context)
			} else if number < screen.top, number >= screen.first {
				missing = missing ?? number
			}
			if let selection { painter.select(number, from: selection.from, to: selection.to, width: screen.columns, at: rect.minY, in: context) }
			for (spot, length) in found where spot.line == number {
				painter.mark(spot.column..<(spot.column + length), at: rect.minY, color: Color.attention.opacity(0.35), in: context)
			}
		}
		if back == 0, let ahead = screen.ahead { painter.draw(ahead, at: rowRect(Int(ahead.line)).minY, in: context) }
		drawCursor(in: context)
		if let missing { Task { await screen.loadHistory(from: max(screen.first, missing - 200), to: missing + 300) } }
	}

	private func drawCursor(in context: CGContext) {
		cursorLine = nil
		guard let screen, let cursor = screen.shownCursor, cursor.visible, back == 0, screen.ended == nil else { return }
		cursorLine = screen.top + cursor.y
		// Past the last column, the next character wraps: it stands in the last one until then.
		let column = min(cursor.x, max(0, screen.columns - 1))
		let rect = CGRect(x: CGFloat(column) * cell.width, y: rowRect(screen.top + cursor.y).minY, width: cell.width, height: cell.height)
		painter.cursor(cursor, in: rect, isActive: isActive, composing: marked, in: context)
	}

	private func spot(at point: CGPoint) -> Spot {
		let local = convert(point, from: nil)
		let row = Int(floor(local.y / cell.height))
		let column = Int((local.x / cell.width).rounded(.down))
		return Spot(line: firstShown + max(0, row), column: min(max(0, column), screen?.columns ?? 0))
	}

	// MARK: Keys

	override func becomeFirstResponder() -> Bool {
		focused?()
		return true
	}

	override func keyDown(with event: NSEvent) {
		guard takesInput else { return }
		if isScrolling { return scroll(by: event) }
		// While a character is being composed, the keys are the input method's.
		if marked.isEmpty, let name = Self.keyName(event) {
			back = 0
			select(nil)
			deliver(.key(name))
			return
		}
		interpretKeyEvents([event])
	}

	/// The keys of tmux's copy mode that move: arrows, j and k, the pages, g and G; q or Escape leave it.
	private func scroll(by event: NSEvent) {
		guard let screen else { return }
		let page = max(1, Self.fitting(bounds.size, cell: cell).rows - 1)
		let most = screen.top - screen.first
		switch (Int(event.keyCode), event.charactersIgnoringModifiers ?? "") {
		case (0x7E, _), (_, "k"): back += 1
		case (0x7D, _), (_, "j"): back -= 1
		case (0x74, _), (_, "b"): back += page
		case (0x79, _), (_, "f"), (_, " "): back -= page
		case (_, "g"): back = most
		case (_, "G"): back = 0
		case (0x35, _), (_, "q"):
			isScrolling = false
			back = 0
		default: return
		}
		back = min(max(back, 0), most)
		needsDisplay = true
	}

	/// Through the user's tmux keys to the program; the user hears when it could not be sent. Keys, text and pastes all
	/// leave here, and only from the pane with the keyboard in the part the user is in: AppKit's first responder can
	/// still be another view for a moment.
	private func deliver(_ input: ScreenInput) {
		guard isActive else { return }
		if keys?(input) != true { refused?() }
	}

	/// tmux's name of a key that is not plain text: `Enter`, `C-a`, `M-Left`, `S-F5`.
	static func keyName(_ event: NSEvent) -> String? {
		let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
		guard !flags.contains(.command) else { return nil }
		let special: [Int: String] = [
			0x24: "Enter", 0x4C: "Enter", 0x30: "Tab", 0x33: "BSpace", 0x35: "Escape", 0x75: "DC", 0x72: "IC",
			0x7B: "Left", 0x7C: "Right", 0x7D: "Down", 0x7E: "Up", 0x73: "Home", 0x77: "End", 0x74: "PPage", 0x79: "NPage",
			0x7A: "F1", 0x78: "F2", 0x63: "F3", 0x76: "F4", 0x60: "F5", 0x61: "F6", 0x62: "F7", 0x64: "F8", 0x65: "F9", 0x6D: "F10", 0x67: "F11", 0x6F: "F12",
		]
		var prefix = ""
		if flags.contains(.control) { prefix += "C-" }
		if flags.contains(.option), Keyboard.optionIsMeta { prefix += "M-" }
		if let name = special[Int(event.keyCode)] {
			if name == "Tab", flags.contains(.shift) { return prefix.isEmpty ? "BTab" : prefix + "BTab" }
			if flags.contains(.shift) { prefix += "S-" }
			return prefix + name
		}
		guard !prefix.isEmpty, let letters = event.charactersIgnoringModifiers, let letter = letters.unicodeScalars.first else { return nil }
		// C-a for a letter; with shift, tmux names the capital.
		let character = flags.contains(.shift) && !flags.contains(.control) ? letters : String(Character(letter)).lowercased()
		return prefix + character
	}

	enum Keyboard {
		/// Option writes characters, as everywhere on a Mac; with this it is Meta for the program.
		static var optionIsMeta: Bool { UserDefaults.standard.bool(forKey: "terminal.optionIsMeta") }
	}

	override func doCommand(by _: Selector) {}

	@objc func copy(_: Any?) {
		guard let selected else { return }
		Platform.copy(selected)
	}

	@objc func paste(_: Any?) {
		guard takesInput, let text = NSPasteboard.general.string(forType: .string) else { return }
		back = 0
		deliver(.paste(text))
	}

	override func selectAll(_: Any?) {
		guard let screen else { return }
		select((Spot(line: screen.first, column: 0), Spot(line: screen.top + screen.rows - 1, column: screen.columns)))
	}

	/// A selection keeps its text as it shows now.
	private func select(_ range: (from: Spot, to: Spot)?) {
		selection = range
		selected = range.flatMap { range in screen.map { $0.text(from: range.from, to: range.to) } }
		needsDisplay = true
	}

	// MARK: Text input

	func insertText(_ string: Any, replacementRange _: NSRange) {
		let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
		marked = ""
		guard takesInput, !text.isEmpty else { return }
		back = 0
		select(nil)
		deliver(.text(text))
		needsDisplay = true
	}

	func setMarkedText(_ string: Any, selectedRange _: NSRange, replacementRange _: NSRange) {
		marked = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
		needsDisplay = true
	}

	func unmarkText() { marked = "" }
	func selectedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
	func markedRange() -> NSRange { marked.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: 0, length: (marked as NSString).length) }
	func hasMarkedText() -> Bool { !marked.isEmpty }
	func attributedSubstring(forProposedRange _: NSRange, actualRange _: NSRangePointer?) -> NSAttributedString? { nil }
	func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
	func characterIndex(for _: NSPoint) -> Int { NSNotFound }

	func firstRect(forCharacterRange _: NSRange, actualRange _: NSRangePointer?) -> NSRect {
		guard let screen, let cursor = screen.cursor else { return .zero }
		let rect = CGRect(x: CGFloat(cursor.x) * cell.width, y: rowRect(screen.top + cursor.y).minY, width: cell.width, height: cell.height)
		return window?.convertToScreen(convert(rect, to: nil)) ?? .zero
	}

	// MARK: Mouse

	/// The program asked for the mouse, and shift does not keep it here.
	private func programTakes(_ event: NSEvent) -> Bool {
		isLive && screen?.modes.mouse != nil && !event.modifierFlags.contains(.shift) && back == 0
	}

	private func send(_ action: String, _ button: String, _ event: NSEvent) {
		let spot = spot(at: event.locationInWindow)
		guard let screen else { return }
		var mods = ""
		if event.modifierFlags.contains(.shift) { mods += "S" }
		if event.modifierFlags.contains(.option) { mods += "M" }
		if event.modifierFlags.contains(.control) { mods += "C" }
		// Past the edges of the pane, the program gets its edge: a drag goes on outside it.
		let y = min(max(spot.line - screen.top, 0), max(screen.rows - 1, 0))
		let x = min(max(spot.column, 0), max(screen.columns - 1, 0))
		screen.send([.mouse(action, button, y, x, mods)])
	}

	override func mouseDown(with event: NSEvent) {
		guard takesInput else { return clicked?() ?? () }
		window?.makeFirstResponder(self)
		clicked?()
		if event.modifierFlags.contains(.command), let screen, let link = screen.link(at: spot(at: event.locationInWindow)) {
			NSWorkspace.shared.open(link)
			return
		}
		if programTakes(event) { return send("press", "left", event) }
		let spot = spot(at: event.locationInWindow)
		switch event.clickCount {
		case 2: select(screen?.word(at: spot))
		case 3: select(screen?.wholeLine(at: spot))
		default: select(nil)
		}
		anchor = (spot, event.clickCount)
	}

	override func mouseDragged(with event: NSEvent) {
		if programTakes(event) {
			if screen?.modes.mouse != .click { send("drag", "left", event) }
			return
		}
		guard case let (start, clicks)? = anchor else { return }
		let spot = spot(at: event.locationInWindow)
		selection = clicks >= 2 ? (min(start, spot), max(start, spot)) : (start, spot)
		_ = autoscroll(with: event)
		needsDisplay = true
	}

	override func mouseUp(with event: NSEvent) {
		if programTakes(event) { return send("release", "left", event) }
		if anchor != nil { select(selection.flatMap { $0.from == $0.to ? nil : $0 }) }
		anchor = nil
	}

	override func rightMouseDown(with event: NSEvent) {
		if programTakes(event) { return send("press", "right", event) }
		super.rightMouseDown(with: event)
	}

	/// The right mouse button, when the program does not take it: what one expects of a terminal.
	override func menu(for _: NSEvent) -> NSMenu? {
		let menu = NSMenu()
		let copy = menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "c")
		copy.isEnabled = selected != nil
		menu.addItem(withTitle: "Paste", action: #selector(paste(_:)), keyEquivalent: "v").isEnabled = takesInput
		menu.addItem(withTitle: "Select All", action: #selector(selectAll(_:)), keyEquivalent: "a")
		menu.addItem(.separator())
		menu.addItem(withTitle: "Find…", action: #selector(findAsked), keyEquivalent: "f")
		menu.addItem(withTitle: isScrolling ? "Leave Scrolling" : "Scroll Back", action: #selector(toggleScrolling), keyEquivalent: "")
		for item in menu.items { item.target = self }
		menu.autoenablesItems = false
		return menu
	}

	/// The terminal's find bar, as ⌘F opens it.
	var asksFind: () -> Void = {}

	@objc private func findAsked() { asksFind() }

	@objc private func toggleScrolling() {
		isScrolling.toggle()
		back = 0
		needsDisplay = true
	}

	override func scrollWheel(with event: NSEvent) {
		guard let screen else { return }
		if programTakes(event), screen.modes.alternate == true {
			wheel += event.scrollingDeltaY / (event.hasPreciseScrollingDeltas ? cell.height : 1)
			while abs(wheel) >= 1 {
				send("press", wheel > 0 ? "wheel-up" : "wheel-down", event)
				wheel -= wheel > 0 ? 1 : -1
			}
			return
		}
		wheel += event.scrollingDeltaY / (event.hasPreciseScrollingDeltas ? cell.height : 0.33)
		let lines = Int(wheel)
		guard lines != 0 else { return }
		wheel -= CGFloat(lines)
		let most = max(0, screen.top - screen.first + max(0, screen.rows - Self.fitting(bounds.size, cell: cell).rows))
		back = min(max(back + lines, 0), most)
		needsDisplay = true
	}

	// MARK: Find

	/// Marks every place of `text` in the lines known here, and shows the newest.
	func find(_ text: String) -> Int {
		found = screen?.find(text) ?? [:]
		if let newest = found.keys.map(\.line).max() { show(newest) }
		needsDisplay = true
		return found.count
	}

	/// Scrolls so that this line is in sight.
	func show(_ number: Int) {
		guard let screen else { return }
		let visible = Self.fitting(bounds.size, cell: cell).rows
		let shownTop = screen.top - back
		if number < shownTop || number >= shownTop + visible { back = min(max(0, screen.top - number + visible / 3), screen.top - screen.first) }
		needsDisplay = true
	}

	// MARK: Accessibility

	override func isAccessibilityElement() -> Bool { true }
	override func accessibilityRole() -> NSAccessibility.Role? { .textArea }
	override func accessibilityValue() -> Any? { screen?.shownText ?? "" }
}
