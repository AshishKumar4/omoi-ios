import OmpKit
import SwiftUI

#if os(macOS)
	import AppKit
#else
	import UIKit
#endif

/// A formula written in a line of Markdown: its TeX, whether it was written to stand on a line of its own (in a list, a
/// quote or a table it stands in the line all the same), and which of the line's runs it is: two alike side by side are
/// two.
nonisolated struct InlineFormula: Hashable, Sendable {
	let tex: String
	let isDisplay: Bool
	let run: Int
}

/// The runs of a text that are formulas; their characters are the formula as written, marks and all.
nonisolated enum FormulaKey: AttributedStringKey {
	typealias Value = InlineFormula
	static let name = "omoi.formula"
}

extension NSAttributedString.Key {
	/// What a drawn formula is as text: all of it as written. It is what is copied, quoted and read aloud of it.
	nonisolated static let formulaSource = NSAttributedString.Key("omoi.formulaSource")
}

extension NSAttributedString {
	/// The words of `range` as they were written: each drawn formula as its TeX with its marks.
	func source(in range: NSRange) -> String {
		var text = ""
		enumerateAttribute(.formulaSource, in: range) { value, part, _ in
			// Each formula is one character; two alike side by side can be one part.
			if let source = value as? String { text += String(repeating: source, count: part.length) } else { text += (string as NSString).substring(with: part) }
		}
		return text
	}

	/// All of it as it was written.
	var source: String { source(in: NSRange(location: 0, length: length)) }
}

/// A formula as the shared core lays it out, made into paths once. In em of the text it stands in: `x` right and `y`
/// down from its top left corner, its baseline at `height`. It never changes, whoever draws it, on whichever thread.
nonisolated final class Formula: @unchecked Sendable {
	let width: CGFloat
	/// How far it stands above its baseline.
	let height: CGFloat
	/// How far it hangs below it.
	let depth: CGFloat
	/// What it paints, in the order it paints it: a box of `\colorbox` before what stands on it.
	let strokes: [Stroke]
	/// The tints TeX asked for, as places in the order `Tint` names them.
	let tints: Set<Int>

	/// Marks of one ink and one way of painting, one after the other. `ink` is the place of a tint in the order `Tint`
	/// names them; none is the color of the text around the formula.
	nonisolated struct Stroke {
		nonisolated enum Way {
			/// Glyphs and boxes.
			case winding
			/// Large delimiters and the signs of roots.
			case evenOdd
			/// A line as wide as this.
			case line(CGFloat)
		}

		let ink: Int?
		let way: Way
		let path: CGMutablePath
	}

	@MainActor private static let kept = Remembered<Formula?>()
	/// The outline of each glyph, 1 em high: a formula paints copies of them.
	@MainActor private static var outlines: [UInt64: CGPath] = [:]

	/// The formula of `tex`, in a line or on one of its own (`display`); none where the core cannot lay it out, and it
	/// shows as its source.
	@MainActor static func of(_ tex: String, display: Bool) -> Formula? {
		kept((display ? "D" : "T") + tex) { mathDrawing(tex: tex, display: display).map(Formula.init) }
	}

	@MainActor private init(_ drawing: MathDrawing) {
		(width, height, depth) = (CGFloat(drawing.width), CGFloat(drawing.height), CGFloat(drawing.depth))
		var strokes: [Stroke] = []
		/// The path the next mark goes into: the last one where it is of the same ink and way, else a new one.
		func path(_ ink: UInt32?, _ way: Stroke.Way) -> CGMutablePath {
			let ink = ink.map(Int.init)
			if let last = strokes.last, last.ink == ink, case (.winding, .winding) = (last.way, way) { return last.path }
			if let last = strokes.last, last.ink == ink, case (.evenOdd, .evenOdd) = (last.way, way) { return last.path }
			let made = Stroke(ink: ink, way: way, path: CGMutablePath())
			strokes.append(made)
			return made.path
		}
		for mark in drawing.marks {
			switch mark {
			case .glyph(let face, let code, let x, let y, let size, let ink):
				let place = CGAffineTransform(translationX: CGFloat(x), y: CGFloat(y)).scaledBy(x: CGFloat(size), y: CGFloat(size))
				path(ink, .winding).addPath(Self.outline(face: face, code: code), transform: place)
			case .rule(let x, let y, let width, let height, let ink):
				path(ink, .winding).addRect(CGRect(x: CGFloat(x), y: CGFloat(y), width: CGFloat(width), height: CGFloat(height)))
			case .path(let x, let y, let steps, let stroke, let ink):
				let place = CGAffineTransform(translationX: CGFloat(x), y: CGFloat(y))
				if let stroke {
					let line = CGMutablePath()
					Self.trace(steps, into: line, transform: place)
					strokes.append(Stroke(ink: ink.map(Int.init), way: .line(CGFloat(stroke)), path: line))
				} else {
					Self.trace(steps, into: path(ink, .evenOdd), transform: place)
				}
			}
		}
		self.strokes = strokes
		tints = Set(strokes.compactMap(\.ink))
	}

	@MainActor private static func outline(face: UInt8, code: UInt32) -> CGPath {
		let key = UInt64(face) << 32 | UInt64(code)
		if let found = outlines[key] { return found }
		let made = CGMutablePath()
		trace(mathOutline(face: face, code: code), into: made, transform: .identity)
		outlines[key] = made
		return made
	}

	private static func trace(_ steps: [MathStep], into path: CGMutablePath, transform: CGAffineTransform) {
		for step in steps {
			switch step {
			case .move(let x, let y): path.move(to: CGPoint(x: CGFloat(x), y: CGFloat(y)), transform: transform)
			case .line(let x, let y): path.addLine(to: CGPoint(x: CGFloat(x), y: CGFloat(y)), transform: transform)
			case .curve(let x1, let y1, let x2, let y2, let x, let y):
				path.addCurve(to: CGPoint(x: CGFloat(x), y: CGFloat(y)), control1: CGPoint(x: CGFloat(x1), y: CGFloat(y1)), control2: CGPoint(x: CGFloat(x2), y: CGFloat(y2)), transform: transform)
			case .close: path.closeSubpath()
			}
		}
	}

	/// As small as a formula too wide for the room is set, before it moves sideways or shows as written instead.
	static let least: CGFloat = 0.8

	/// How large an em is for it to fit `size`, where it was shrunk to fit a line.
	func em(in size: CGSize) -> CGFloat { height + depth > 0 ? size.height / (height + depth) : width > 0 ? size.width / width : 1 }

	/// Paints it from `origin`, its top left corner, `em` points to an em, in its order: in `color`, or the color of a
	/// tint where TeX asked for one (`tint`, by its place in the order `Tint` names them).
	func draw(in context: CGContext, at origin: CGPoint, em: CGFloat, color: CGColor, tint: (Int) -> CGColor) {
		context.saveGState()
		context.translateBy(x: origin.x, y: origin.y)
		context.scaleBy(x: em, y: em)
		for stroke in strokes {
			let ink = stroke.ink.map(tint) ?? color
			context.addPath(stroke.path)
			switch stroke.way {
			case .winding:
				context.setFillColor(ink)
				context.fillPath(using: .winding)
			case .evenOdd:
				context.setFillColor(ink)
				context.fillPath(using: .evenOdd)
			case .line(let width):
				context.setStrokeColor(ink)
				context.setLineWidth(width)
				context.strokePath()
			}
		}
		context.restoreGState()
	}

	/// The same, as SwiftUI paints it, where `shading` is the text's own color.
	func paint(in context: inout GraphicsContext, em: CGFloat, shading: GraphicsContext.Shading, tint: (Int) -> Color) {
		context.scaleBy(x: em, y: em)
		for stroke in strokes {
			let ink = stroke.ink.map { GraphicsContext.Shading.color(tint($0)) } ?? shading
			switch stroke.way {
			case .winding: context.fill(Path(stroke.path), with: ink)
			case .evenOdd: context.fill(Path(stroke.path), with: ink, style: FillStyle(eoFill: true))
			case .line(let width): context.stroke(Path(stroke.path), with: ink, lineWidth: width)
			}
		}
	}
}

@MainActor extension Formula {
	/// The colors of the tints it paints, light or dark as they are drawn.
	var tintColors: [Int: Color] { Dictionary(uniqueKeysWithValues: tints.compactMap { ink in Tint(rawValue: ink).map { (ink, Color.of($0)) } }) }
}

#if os(macOS)
	/// A formula in a line of text: on the line's baseline, as high and as deep as it is, in the text's own color, which
	/// is asked for each time it is drawn, light or dark. It is drawn from its paths, sharp at any scale. A line too
	/// narrow for it gets it smaller, and never wider.
	nonisolated final class FormulaAttachment: NSTextAttachment {
		private let formula: Formula
		/// How large the text's letters are.
		private let size: CGFloat
		private let color: NSColor
		private let tints: [Int: NSColor]

		init(_ formula: Formula, size: CGFloat, color: NSColor, tints: [Int: NSColor]) {
			(self.formula, self.size, self.color, self.tints) = (formula, size, color, tints)
			super.init(data: nil, ofType: nil)
			// Drawn by TextKit from its image, in the text's own drawing: no view of its own.
			allowsTextAttachmentView = false
		}

		required init?(coder _: NSCoder) { nil }

		private func bounds(in room: CGFloat) -> CGRect {
			let wide = formula.width * size
			let em = room > 0 && wide > room ? size * room / wide : size
			return CGRect(x: 0, y: -formula.depth * em, width: formula.width * em, height: (formula.height + formula.depth) * em)
		}

		override func attachmentBounds(for _: [NSAttributedString.Key: Any], location _: any NSTextLocation, textContainer _: NSTextContainer?, proposedLineFragment: CGRect, position _: CGPoint) -> CGRect {
			bounds(in: proposedLineFragment.width)
		}

		override func attachmentBounds(for _: NSTextContainer?, proposedLineFragment: CGRect, glyphPosition _: CGPoint, characterIndex _: Int) -> CGRect { bounds(in: proposedLineFragment.width) }

		override func image(for bounds: CGRect, attributes _: [NSAttributedString.Key: Any], location _: any NSTextLocation, textContainer _: NSTextContainer?) -> NSImage? { image(bounds.size) }

		override func image(forBounds imageBounds: CGRect, textContainer _: NSTextContainer?, characterIndex _: Int) -> NSImage? { image(imageBounds.size) }

		private func image(_ size: CGSize) -> NSImage {
			let (formula, color, tints) = (formula, color, tints)
			return NSImage(size: size, flipped: true) { rect in
				guard let context = NSGraphicsContext.current?.cgContext else { return false }
				// Asked now, in the light it is drawn in.
				formula.draw(in: context, at: rect.origin, em: formula.em(in: rect.size), color: color.cgColor) { tints[$0]?.cgColor ?? color.cgColor }
				return true
			}
		}
	}

	@MainActor extension Formula {
		/// The formula as one character of a text, set in `font`, opening `link` where its words lead somewhere; the
		/// character is its source to whoever copies or reads it.
		func letter(source: String, font: NSFont, color: Color, link: URL? = nil) -> NSAttributedString {
			let tints = tintColors.mapValues { NSColor($0) }
			let letter = NSMutableAttributedString(attributedString: NSAttributedString(attachment: FormulaAttachment(self, size: font.pointSize, color: NSColor(color), tints: tints)))
			var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor(color), .formulaSource: source]
			if let link { attributes[.link] = link }
			letter.addAttributes(attributes, range: NSRange(location: 0, length: letter.length))
			return letter
		}
	}
#else
	@MainActor extension Formula {
		private static let images = Remembered<CGImage?>()

		/// The room of a line of the conversation: the screen's width within the margins.
		static var room: CGFloat {
			let screen = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen.bounds.width }.first ?? 402
			return screen - Stage.side * 2
		}

		/// Drawn at `em` points to an em on the screen's pixels. Of one color, the text it stands in gives it its own;
		/// where TeX asked for tints, in `color` and those, resolved in the light `scheme` is.
		func image(tex: String, em: CGFloat, scale: CGFloat, color: Color, scheme: ColorScheme) -> CGImage? {
			let size = CGSize(width: max(1, ceil(width * em)), height: max(1, ceil((height + depth) * em)))
			let format = UIGraphicsImageRendererFormat()
			format.scale = scale
			let traits = UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
			let resolve = { (color: Color) in UIColor(color).resolvedColor(with: traits).cgColor }
			let ink = tints.isEmpty ? UIColor.black.cgColor : resolve(color)
			let inks = tintColors.mapValues(resolve)
			let key = tints.isEmpty ? "\(em)\u{0}\(scale)\u{0}\(tex)" : "\(em)\u{0}\(scale)\u{0}\(scheme)\u{0}\(Look.shared.themes)\u{0}\(ink)\u{0}\(tex)"
			return Self.images(key) {
				UIGraphicsImageRenderer(size: size, format: format).image { drawing in
					draw(in: drawing.cgContext, at: .zero, em: em, color: ink) { inks[$0] ?? ink }
				}.cgImage
			}
		}
	}

	/// A formula on lines of its own, as wide as it is; one a little too wide for the room is set a little smaller, a
	/// wider one moves sideways, and never widens the conversation. One the core cannot lay out shows its source as code.
	struct FormulaBlock: View {
		let tex: String
		let source: String
		let size: CGFloat

		var body: some View {
			if let formula = Formula.of(tex, display: true), formula.width > 0 {
				let em = size * Look.shared.size
				let (wide, high) = (formula.width * em, (formula.height + formula.depth) * em)
				let (tints, ink) = (formula.tintColors, Color.ink)
				// As wide as the room lets it be, up to its own width; its height follows.
				let drawn = Canvas { context, room in formula.paint(in: &context, em: room.width / formula.width, shading: .style(.foreground)) { tints[$0] ?? ink } }
					.aspectRatio(wide / max(high, 1), contentMode: .fit)
				ViewThatFits(in: .horizontal) {
					drawn.frame(minWidth: wide * Formula.least, idealWidth: wide * Formula.least, maxWidth: wide)
					ScrollView(.horizontal) { drawn.frame(width: wide, height: high).padding(.vertical, 2) }.scrollIndicators(.hidden)
				}
				.frame(maxWidth: .infinity)
				.foregroundStyle(Color.ink)
				.accessibilityElement()
				.accessibilityLabel(source)
			} else {
				Text(source).font(.mono(size - 2.5)).foregroundStyle(Color.of(.green)).frame(maxWidth: .infinity, alignment: .leading)
			}
		}
	}
#endif
