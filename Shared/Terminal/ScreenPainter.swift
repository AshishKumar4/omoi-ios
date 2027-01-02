import CoreText
import OmpKit
import SwiftUI

/// Draws the lines of a screen with Core Text, on the Mac and the iPhone alike: each cell where the computer put it, a
/// glyph that falls back to another font included. The view around it decides which lines show where; both views are
/// flipped, the first line at the top.
@MainActor final class ScreenPainter {
	struct Fonts {
		let regular: CTFont
		let bold: CTFont
		let italic: CTFont
		let boldItalic: CTFont
		let cell: CGSize
		let ascent: CGFloat

		init(size: CGFloat) {
			regular = PlatformFont.monospacedSystemFont(ofSize: size, weight: .regular) as CTFont
			bold = PlatformFont.monospacedSystemFont(ofSize: size, weight: .bold) as CTFont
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

	private(set) var fonts: Fonts
	var size: CGFloat {
		didSet {
			guard size != oldValue else { return }
			fonts = Fonts(size: size)
			(shapes, olderShapes) = ([:], [:])
		}
	}

	var cell: CGSize { fonts.cell }

	init(size: CGFloat) {
		self.size = size
		fonts = Fonts(size: size)
	}

	/// How many columns and rows fit in a size.
	func fitting(_ size: CGSize) -> (columns: Int, rows: Int) {
		(max(2, Int(size.width / cell.width)), max(1, Int(size.height / cell.height)))
	}

	/// A whole drawing begins: what the one before did not use is let go.
	func beginWhole() { begin(whole: true) }

	/// A drawing begins. A whole one lets go of what the one before did not use. One of some lines lets go once more runs
	/// are kept than the last whole one drew: a program that writes in one place makes new runs without end.
	func begin(whole: Bool) {
		if isWhole { screenful = drawn }
		(isWhole, drawn) = (whole, 0)
		colors = [:]
		if whole { (olderShapes, shapes) = (shapes, [:]) }
	}

	// MARK: Lines

	private struct ColorKey: Hashable {
		let style: TerminalStyle
		let isText: Bool
	}

	/// The colors of the styles of this drawing: in the next the light or the theme can be another.
	private var colors: [ColorKey: (text: PlatformColor, ground: PlatformColor?)] = [:]

	/// One line of cells, from the left edge, its top at `y`.
	func draw(_ line: TerminalLine, styles: [Int: TerminalStyle], at y: CGFloat, in context: CGContext) {
		context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
		var column = 0
		for run in line.runs {
			let style = styles[run.style] ?? .plain
			let width = max(1, style.width)
			let cells = run.cells
			let x = CGFloat(column) * cell.width
			let span = CGRect(x: x, y: y, width: CGFloat(cells * width) * cell.width, height: cell.height)
			let key = ColorKey(style: style, isText: !run.isPicture)
			var (foreground, background) = colors[key] ?? TerminalColors.drawn(style, isText: key.isText)
			colors[key] = (foreground, background)
			if style.traits.contains(.dim) { foreground = foreground.withAlphaComponent(0.55) }
			if let background {
				context.setFillColor(background.cgColor)
				context.fill(span.integral)
			}
			if !style.traits.contains(.hidden), !run.text.allSatisfy({ $0 == " " }) {
				draw(run, traits: style.traits, color: foreground, from: x, width: CGFloat(width) * cell.width, baseline: y + fonts.ascent, in: context)
			}
			decorate(span, style: style, color: foreground, in: context)
			column += cells * width
		}
	}

	/// How a program looked as its terminal was left, from the top, until it shows itself: faint, since none of it is live.
	func draw(_ before: Screen.Picture, in context: CGContext) {
		context.saveGState()
		defer { context.restoreGState() }
		context.setAlpha(0.45)
		for (index, line) in before.lines.enumerated() { draw(line, styles: before.styles, at: CGFloat(index) * cell.height, in: context) }
	}

	/// Columns of a line in a color over the text, as a selection or what was found.
	func mark(_ columns: Range<Int>, at y: CGFloat, color: Color, in context: CGContext) {
		guard !columns.isEmpty else { return }
		context.setFillColor(PlatformColor(color).cgColor)
		context.fill(CGRect(x: CGFloat(columns.lowerBound) * cell.width, y: y, width: CGFloat(columns.count) * cell.width, height: cell.height))
	}

	/// The part of a selection on line `number`, of a screen `width` columns wide.
	func select(_ number: Int, from: Screen.Spot, to: Screen.Spot, width: Int, at y: CGFloat, in context: CGContext) {
		let (start, end) = from < to ? (from, to) : (to, from)
		guard number >= start.line, number <= end.line else { return }
		let first = number == start.line ? start.column : 0
		let last = number == end.line ? end.column : width
		guard last > first else { return }
		mark(first..<last, at: y, color: Color.accent.opacity(0.32), in: context)
	}

	/// What was typed and is still on its way, over the line it goes into, its top at `y`.
	func draw(_ ahead: AheadText, at y: CGFloat, in context: CGContext) {
		let run = TerminalLine.Run(ahead.text)
		let x = CGFloat(ahead.column) * cell.width
		context.setFillColor(TerminalColors.background.cgColor)
		context.fill(CGRect(x: x, y: y, width: CGFloat(run.cells) * cell.width, height: cell.height).integral)
		context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
		draw(run, traits: [], color: TerminalColors.foreground, from: x, width: cell.width, baseline: y + fonts.ascent, in: context)
	}

	/// The cursor in its cell, in the shape the program asked for; solid where the keyboard is. What an input method
	/// composes stands over it.
	func cursor(_ cursor: ScreenStep.Cursor, in rect: CGRect, isActive: Bool, composing: String, in context: CGContext) {
		let color = PlatformColor(Color.ink)
		switch cursor.shape {
		case 3, 4:
			context.setFillColor(color.cgColor)
			context.fill(CGRect(x: rect.minX, y: rect.maxY - 2, width: rect.width, height: 2))
		case 5, 6:
			context.setFillColor(color.cgColor)
			context.fill(CGRect(x: rect.minX, y: rect.minY, width: 2, height: rect.height))
		default:
			if isActive {
				context.setFillColor(color.withAlphaComponent(0.85).cgColor)
				context.fill(rect)
			} else {
				context.setStrokeColor(color.cgColor)
				context.stroke(rect.insetBy(dx: 0.5, dy: 0.5), width: 1)
			}
		}
		guard !composing.isEmpty else { return }
		let text = NSAttributedString(string: composing, attributes: [.font: fonts.regular, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true])
		context.setFillColor(TerminalColors.background.cgColor)
		context.fill(CGRect(x: rect.minX, y: rect.minY, width: CGFloat(composing.count) * cell.width, height: cell.height))
		context.setFillColor(color.cgColor)
		context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
		context.textPosition = CGPoint(x: rect.minX, y: rect.minY + fonts.ascent)
		CTLineDraw(CTLineCreateWithAttributedString(text as CFAttributedString), context)
	}

	// MARK: Glyphs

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
	/// it scrolled.
	private var shapes: [ShapeKey: Shaped] = [:]
	private var olderShapes: [ShapeKey: Shaped] = [:]
	/// The drawing now is a whole one.
	private var isWhole = false
	/// Runs drawn since the drawing began, and in the last whole one.
	private var drawn = 0
	private var screenful = 0

	private func draw(_ run: TerminalLine.Run, traits: TerminalStyle.Traits, color: PlatformColor, from x: CGFloat, width: CGFloat, baseline: CGFloat, in context: CGContext) {
		let key = ShapeKey(run: run, traits: traits.intersection([.bold, .italic]), width: Int((width / cell.width).rounded()))
		drawn += 1
		if !isWhole, shapes[key] == nil, shapes.count > screenful { (olderShapes, shapes) = (shapes, [:]) }
		let shaped = shapes[key] ?? olderShapes[key] ?? shape(run, font: fonts.font(traits), width: width)
		shapes[key] = shaped
		context.setFillColor(color.cgColor)
		for piece in shaped.pieces {
			// Positions are in text space, which the text matrix turns upside down for the flipped view.
			let positions = piece.positions.map { CGPoint(x: x + $0.x, y: -baseline) }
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
			let runFont = ((CTRunGetAttributes(glyphRun) as? [NSAttributedString.Key: Any])?[.font] as? PlatformFont).map { $0 as CTFont } ?? font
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

	private func decorate(_ span: CGRect, style: TerminalStyle, color: PlatformColor, in context: CGContext) {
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

	private func line(at y: CGFloat, _ span: CGRect, _ color: PlatformColor, _ context: CGContext) {
		context.setStrokeColor(color.cgColor)
		context.move(to: CGPoint(x: span.minX, y: y))
		context.addLine(to: CGPoint(x: span.maxX, y: y))
		context.strokePath()
	}
}

private extension TerminalLine.Run {
	/// Made of blocks, lines and the parts of a status line: its colors are those of a picture.
	var isPicture: Bool {
		text.unicodeScalars.allSatisfy { scalar in
			switch scalar.value {
			case 0x20, 0x2500...0x259F, 0x2800...0x28FF, 0xE0A0...0xE0D7, 0x1FB00...0x1FBFF: true
			default: false
			}
		}
	}
}
