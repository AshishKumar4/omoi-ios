import AppKit
import CoreText
import OmpKit
import SwiftUI

/// A screen drawn with Core Text: each cell where the computer put it, its history above, the selection, the cursor.
/// It takes the keys, the mouse and the pasteboard for the program in its pane.
final class ScreenView: NSView, NSTextInputClient {
	/// A place in the text: the number of a line, as the computer counts them, and a column.
	struct Spot: Comparable, Hashable {
		var line: Int
		var column: Int
		static func < (a: Self, b: Self) -> Bool { (a.line, a.column) < (b.line, b.column) }
	}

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
	/// A step was drawn.
	var stepped: (() -> Void)?
	/// The keys move through the history, as in tmux's copy mode, until q or Escape.
	var isScrolling = false
	/// What is only looked at takes no keys, no clicks and no clipboard of its program.
	var takesInput = true
	/// Input reaches the program only once its screen is shown, and while it runs: a click on a screen still on its way
	/// goes nowhere.
	private var isLive: Bool { takesInput && screen?.hasShown == true && screen?.ended == nil }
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

	override var isFlipped: Bool { true }
	override var acceptsFirstResponder: Bool { true }
	override var isOpaque: Bool { true }

	// MARK: Measure

	private var fonts = Fonts(size: 13)

	struct Fonts {
		let regular: CTFont
		let bold: CTFont
		let italic: CTFont
		let boldItalic: CTFont
		let cell: CGSize
		let ascent: CGFloat

		init(size: CGFloat) {
			regular = NSFont.monospacedSystemFont(ofSize: size, weight: .regular) as CTFont
			bold = NSFont.monospacedSystemFont(ofSize: size, weight: .bold) as CTFont
			italic = CTFontCreateCopyWithSymbolicTraits(regular, size, nil, .traitItalic, .traitItalic) ?? regular
			boldItalic = CTFontCreateCopyWithSymbolicTraits(bold, size, nil, .traitItalic, .traitItalic) ?? bold
			var glyph = CGGlyph()
			var zero: UniChar = 0x30
			CTFontGetGlyphsForCharacters(regular, &zero, &glyph, 1)
			var advance = CGSize()
			CTFontGetAdvancesForGlyphs(regular, .horizontal, &glyph, &advance, 1)
			ascent = ceil(CTFontGetAscent(regular)) + 1
			cell = CGSize(width: advance.width, height: ascent + ceil(CTFontGetDescent(regular)) + 2)
		}

		func font(_ traits: TerminalStyle.Traits) -> CTFont {
			switch (traits.contains(.bold), traits.contains(.italic)) {
			case (true, true): boldItalic
			case (true, false): bold
			case (false, true): italic
			case (false, false): regular
			}
		}
	}

	var fontSize: CGFloat = 13 {
		didSet {
			guard fontSize != oldValue else { return }
			fonts = Fonts(size: fontSize)
			(shapes, olderShapes) = ([:], [:])
			needsDisplay = true
		}
	}

	var cell: CGSize { fonts.cell }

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

	private func line(_ number: Int) -> TerminalLine? {
		guard let screen else { return nil }
		if number >= screen.top { return screen.lines.indices.contains(number - screen.top) ? screen.lines[number - screen.top] : nil }
		return screen.history[number]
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
		TerminalColors.background.setFill()
		dirty.fill()
		guard let screen else { return }
		if dirty.contains(bounds) { (olderShapes, shapes) = (shapes, [:]) }
		context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
		let first = firstShown
		let visible = Self.fitting(bounds.size, cell: cell).rows + 1
		var missing: Int?
		for index in 0..<visible {
			let number = first + index
			let rect = rowRect(number)
			guard rect.intersects(dirty) else { continue }
			if let line = line(number) {
				draw(line, styles: screen.styles, at: rect.minY, number: number, in: context)
			} else if number < screen.top, number >= screen.first {
				missing = missing ?? number
			}
		}
		drawCursor(in: context, first: first)
		if let missing { Task { await screen.loadHistory(from: max(screen.first, missing - 200), to: missing + 300) } }
	}

	private func draw(_ line: TerminalLine, styles: [Int: TerminalStyle], at y: CGFloat, number: Int, in context: CGContext) {
		var column = 0
		for run in line.runs {
			let style = styles[run.style] ?? .plain
			let width = max(1, style.width)
			let cells = run.cells
			let x = CGFloat(column) * cell.width
			let span = CGRect(x: x, y: y, width: CGFloat(cells * width) * cell.width, height: cell.height)
			var (foreground, background) = (style.foreground.map(TerminalColors.color) ?? TerminalColors.foreground, style.background.map(TerminalColors.color))
			if style.traits.contains(.reverse) { (foreground, background) = (background ?? TerminalColors.background, foreground) }
			if style.traits.contains(.dim) { foreground = foreground.withAlphaComponent(0.55) }
			if let background {
				background.setFill()
				context.fill(span.integral)
			}
			if !style.traits.contains(.hidden), !run.text.allSatisfy({ $0 == " " }) {
				draw(run, traits: style.traits, color: foreground, from: x, width: CGFloat(width) * cell.width, baseline: y + fonts.ascent, in: context)
			}
			decorate(span, style: style, color: foreground, in: context)
			column += cells * width
		}
		if let selection { highlight(number, from: selection.from, to: selection.to, in: context, y: y) }
		for (spot, length) in found where spot.line == number {
			NSColor(Color.attention.opacity(0.35)).setFill()
			context.fill(CGRect(x: CGFloat(spot.column) * cell.width, y: y, width: CGFloat(length) * cell.width, height: cell.height))
		}
	}

	/// The glyphs of a run, each placed from where its cell begins: the shaping of a font never moves a cell.
	private struct Shaped {
		struct Piece {
			let font: CTFont
			let glyphs: [CGGlyph]
			/// From the start of the run.
			let positions: [CGPoint]
		}

		let pieces: [Piece]
	}

	private struct ShapeKey: Hashable {
		let run: TerminalLine.Run
		let traits: TerminalStyle.Traits
		let width: Int
	}

	/// Runs shaped for the last whole drawing and since: the same text in the same font is not shaped again, also after
	/// it scrolled. What two drawings in a row did not use is let go.
	private var shapes: [ShapeKey: Shaped] = [:]
	private var olderShapes: [ShapeKey: Shaped] = [:]

	private func draw(_ run: TerminalLine.Run, traits: TerminalStyle.Traits, color: NSColor, from x: CGFloat, width: CGFloat, baseline: CGFloat, in context: CGContext) {
		let key = ShapeKey(run: run, traits: traits.intersection([.bold, .italic]), width: Int((width / cell.width).rounded()))
		let shaped = shapes[key] ?? olderShapes[key] ?? shape(run, font: fonts.font(traits), width: width)
		shapes[key] = shaped
		context.setFillColor(color.cgColor)
		for piece in shaped.pieces {
			let positions = piece.positions.map { CGPoint(x: x + $0.x, y: baseline) }
			CTFontDrawGlyphs(piece.font, piece.glyphs, positions, piece.glyphs.count, context)
		}
	}

	private func shape(_ run: TerminalLine.Run, font: CTFont, width: CGFloat) -> Shaped {
		let text = run.text as NSString
		// The cell of each UTF-16 unit of the text.
		var cellOf: [Int] = []
		cellOf.reserveCapacity(text.length)
		var scalars = run.text.unicodeScalars.makeIterator()
		for (index, count) in (run.clusters ?? Array(repeating: 1, count: run.text.unicodeScalars.count)).enumerated() {
			for _ in 0..<count {
				guard let scalar = scalars.next() else { break }
				cellOf += Array(repeating: index, count: scalar.utf16.count)
			}
		}
		let attributed = NSAttributedString(string: run.text, attributes: [.font: font, .ligature: 0])
		let line = CTLineCreateWithAttributedString(attributed as CFAttributedString)
		var pieces: [Shaped.Piece] = []
		// The first glyph of each cell sets where that cell's glyphs are measured from.
		var starts: [Int: CGFloat] = [:]
		for glyphRun in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
			let count = CTRunGetGlyphCount(glyphRun)
			guard count > 0 else { continue }
			var glyphs = [CGGlyph](repeating: 0, count: count)
			var places = [CGPoint](repeating: .zero, count: count)
			var indices = [CFIndex](repeating: 0, count: count)
			CTRunGetGlyphs(glyphRun, CFRange(), &glyphs)
			CTRunGetPositions(glyphRun, CFRange(), &places)
			CTRunGetStringIndices(glyphRun, CFRange(), &indices)
			// A character the font lacks comes from another one.
			let runFont = ((CTRunGetAttributes(glyphRun) as? [NSAttributedString.Key: Any])?[.font] as? NSFont).map { $0 as CTFont } ?? font
			let positions = (0..<count).map { index in
				let cellIndex = cellOf.indices.contains(indices[index]) ? cellOf[indices[index]] : 0
				let start = starts[cellIndex] ?? places[index].x
				starts[cellIndex] = start
				return CGPoint(x: CGFloat(cellIndex) * width + places[index].x - start, y: 0)
			}
			pieces.append(Shaped.Piece(font: runFont, glyphs: glyphs, positions: positions))
		}
		return Shaped(pieces: pieces)
	}

	private func decorate(_ span: CGRect, style: TerminalStyle, color: NSColor, in context: CGContext) {
		let traits = style.traits
		guard traits.contains(.underline) || traits.contains(.strike) || traits.contains(.overline) else { return }
		context.saveGState()
		defer { context.restoreGState() }
		context.setLineWidth(1)
		if traits.contains(.strike) { line(at: span.midY, span, color, context) }
		if traits.contains(.overline) { line(at: span.minY + 0.5, span, color, context) }
		guard traits.contains(.underline) else { return }
		let under = style.underline.map(TerminalColors.color) ?? color
		let y = span.minY + fonts.ascent + 2
		switch style.underlineShape {
		case 2:
			line(at: y - 1, span, under, context)
			line(at: y + 1, span, under, context)
		case 3:
			context.setStrokeColor(under.cgColor)
			let path = CGMutablePath()
			path.move(to: CGPoint(x: span.minX, y: y))
			var x = span.minX
			while x < span.maxX {
				path.addQuadCurve(to: CGPoint(x: min(x + 3, span.maxX), y: y), control: CGPoint(x: x + 1.5, y: y + (Int(x) / 3 % 2 == 0 ? 2 : -2)))
				x += 3
			}
			context.addPath(path)
			context.strokePath()
		case 4, 5:
			context.setLineDash(phase: 0, lengths: style.underlineShape == 4 ? [1, 2] : [3, 2])
			line(at: y, span, under, context)
		default: line(at: y, span, under, context)
		}
	}

	private func line(at y: CGFloat, _ span: CGRect, _ color: NSColor, _ context: CGContext) {
		context.setStrokeColor(color.cgColor)
		context.move(to: CGPoint(x: span.minX, y: y))
		context.addLine(to: CGPoint(x: span.maxX, y: y))
		context.strokePath()
	}

	private func drawCursor(in context: CGContext, first: Int) {
		cursorLine = nil
		guard let screen, let cursor = screen.cursor, cursor.visible, back == 0, screen.ended == nil else { return }
		cursorLine = screen.top + cursor.y
		// Past the last column, the next character wraps: it stands in the last one until then.
		let column = min(cursor.x, max(0, screen.columns - 1))
		let rect = CGRect(x: CGFloat(column) * cell.width, y: rowRect(screen.top + cursor.y).minY, width: cell.width, height: cell.height)
		let color = NSColor(Color.ink)
		switch cursor.shape {
		case 3, 4: color.setFill(); context.fill(CGRect(x: rect.minX, y: rect.maxY - 2, width: rect.width, height: 2))
		case 5, 6: color.setFill(); context.fill(CGRect(x: rect.minX, y: rect.minY, width: 2, height: rect.height))
		default:
			if isActive {
				color.withAlphaComponent(0.85).setFill()
				context.fill(rect)
			} else {
				color.setStroke()
				context.stroke(rect.insetBy(dx: 0.5, dy: 0.5), width: 1)
			}
		}
		if !marked.isEmpty {
			let text = NSAttributedString(string: marked, attributes: [.font: fonts.regular, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true])
			TerminalColors.background.setFill()
			context.fill(CGRect(x: rect.minX, y: rect.minY, width: CGFloat(marked.count) * cell.width, height: cell.height))
			context.setFillColor(color.cgColor)
			context.textPosition = CGPoint(x: rect.minX, y: rect.minY + fonts.ascent)
			CTLineDraw(CTLineCreateWithAttributedString(text as CFAttributedString), context)
		}
	}

	private func highlight(_ number: Int, from: Spot, to: Spot, in context: CGContext, y: CGFloat) {
		let (start, end) = from < to ? (from, to) : (to, from)
		guard number >= start.line, number <= end.line else { return }
		let first = number == start.line ? start.column : 0
		let last = number == end.line ? end.column : screen?.columns ?? 0
		guard last > first else { return }
		NSColor(Color.accent.opacity(0.32)).setFill()
		context.fill(CGRect(x: CGFloat(first) * cell.width, y: y, width: CGFloat(last - first) * cell.width, height: cell.height))
	}

	// MARK: Text

	/// The text of the selection: wrapped lines join, others end with a line break, nothing trails at their end.
	func text(from: Spot, to: Spot) -> String {
		let (start, end) = from < to ? (from, to) : (to, from)
		var out = ""
		for number in start.line...end.line {
			let cells = cellTexts(line(number))
			let first = number == start.line ? start.column : 0
			let last = number == end.line ? min(end.column, cells.count) : cells.count
			let piece = first < last ? cells[first..<last].joined() : ""
			if number > start.line, line(number)?.wrapped != true { out += "\n" }
			out += line(number)?.wrapped == true || number == end.line ? piece : piece.replacing(/\s+$/, with: "")
		}
		return out
	}

	/// What each column shows; a wide cell takes two columns, the second empty.
	private func cellTexts(_ line: TerminalLine?) -> [String] {
		guard let line else { return [] }
		var columns: [String] = []
		for run in line.runs {
			let width = screen?.styles[run.style]?.width ?? 1
			var scalars = run.text.unicodeScalars.makeIterator()
			for count in run.clusters ?? Array(repeating: 1, count: run.text.unicodeScalars.count) {
				var cellText = ""
				for _ in 0..<count { if let scalar = scalars.next() { cellText.unicodeScalars.append(scalar) } }
				columns.append(cellText)
				if width > 1 { columns += Array(repeating: "", count: width - 1) }
			}
		}
		return columns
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
		guard isLive else { return }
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

	private func deliver(_ input: ScreenInput) {
		if keys?(input) == true { return }
		screen?.send([input])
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

	override func doCommand(by selector: Selector) {}

	@objc func copy(_: Any?) {
		guard let selected else { return }
		Platform.copy(selected)
	}

	@objc func paste(_: Any?) {
		guard isLive, let text = NSPasteboard.general.string(forType: .string) else { return }
		back = 0
		deliver(.paste(text))
	}

	override func selectAll(_: Any?) {
		guard let screen else { return }
		select((Spot(line: screen.first, column: 0), Spot(line: screen.top + screen.rows - 1, column: screen.columns)))
	}

	private func select(_ range: (from: Spot, to: Spot)?) {
		selection = range
		selected = range.map { text(from: $0.from, to: $0.to) }
		needsDisplay = true
	}

	// MARK: Text input

	func insertText(_ string: Any, replacementRange _: NSRange) {
		let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
		marked = ""
		guard isLive, !text.isEmpty else { return }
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
		window?.makeFirstResponder(self)
		if event.modifierFlags.contains(.command), let link = link(at: event.locationInWindow) {
			NSWorkspace.shared.open(link)
			return
		}
		if programTakes(event) { return send("press", "left", event) }
		let spot = spot(at: event.locationInWindow)
		switch event.clickCount {
		case 2: select(word(at: spot))
		case 3: select((Spot(line: spot.line, column: 0), Spot(line: spot.line, column: screen?.columns ?? 0)))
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

	private func word(at spot: Spot) -> (Spot, Spot) {
		let cells = cellTexts(line(spot.line))
		let isWord = { (index: Int) in cells.indices.contains(index) && cells[index].contains { $0.isLetter || $0.isNumber || "-_./~:@".contains($0) } }
		guard isWord(spot.column) else { return (spot, Spot(line: spot.line, column: spot.column + 1)) }
		var (start, end) = (spot.column, spot.column)
		while isWord(start - 1) { start -= 1 }
		while isWord(end + 1) { end += 1 }
		return (Spot(line: spot.line, column: start), Spot(line: spot.line, column: end + 1))
	}

	private static let links = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

	/// An address in the text under the pointer, as a program writes it.
	private func link(at point: CGPoint) -> URL? {
		let spot = spot(at: point)
		let cells = cellTexts(line(spot.line))
		let text = cells.joined()
		guard let matches = Self.links?.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)) else { return nil }
		// Columns to UTF-16 places of the joined text.
		var offset = 0
		var column = 0
		while column < spot.column, column < cells.count {
			offset += (cells[column] as NSString).length
			column += 1
		}
		return matches.first { NSLocationInRange(offset, $0.range) && ($0.url?.scheme?.hasPrefix("http") ?? false) }?.url
	}

	// MARK: Find

	/// Marks every place of `text` in the lines known here, and shows the newest.
	func find(_ text: String) -> Int {
		found = [:]
		guard let screen, !text.isEmpty else {
			needsDisplay = true
			return 0
		}
		var newest: Int?
		for number in screen.first..<(screen.top + screen.rows) {
			let cells = cellTexts(line(number))
			let joined = cells.joined().lowercased()
			var from = joined.startIndex
			while let range = joined.range(of: text.lowercased(), range: from..<joined.endIndex) {
				let column = joined[..<range.lowerBound].count
				found[Spot(line: number, column: column)] = text.count
				newest = number
				from = range.upperBound
			}
		}
		if let newest { show(newest) }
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
	override func accessibilityValue() -> Any? {
		guard let screen else { return "" }
		return (screen.top..<(screen.top + screen.rows)).map { cellTexts(line($0)).joined().replacing(/\s+$/, with: "") }.joined(separator: "\n")
	}
}
