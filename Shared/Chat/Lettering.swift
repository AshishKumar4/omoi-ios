import OmpKit
import SwiftUI

/// The styles of the conversation as attributes of the system's text, for what TextKit lays out: the reader's page, and
/// on the Mac each text of the conversation.
@MainActor enum Lettering {
	static func text(_ size: CGFloat, _ weight: PlatformFont.Weight = .regular) -> PlatformFont { .systemFont(ofSize: size * Look.shared.size, weight: weight) }
	static func mono(_ size: CGFloat, _ weight: PlatformFont.Weight = .regular) -> PlatformFont { .monospacedSystemFont(ofSize: size * Look.shared.size, weight: weight) }

	/// `styled` in `font` and `color`, where its own runs do not ask for code, emphasis, a color or a link. On the Mac a
	/// formula is drawn in the line, in `color`; elsewhere, and where it cannot be drawn, it stays as written, as code.
	static func letters(_ styled: AttributedString, font: PlatformFont, color: Color, codeSize: CGFloat = 14) -> NSMutableAttributedString {
		let result = NSMutableAttributedString()
		for run in styled.runs {
			#if os(macOS)
				if let written = run[FormulaKey.self], let formula = Formula.of(written.tex, display: false) {
					result.append(formula.letter(source: String(styled[run.range].characters), font: font, color: color, link: run.link))
					continue
				}
			#endif
			let intent = run.inlinePresentationIntent ?? []
			var face = intent.contains(.code) ? mono(codeSize) : font
			if intent.contains(.stronglyEmphasized) { face = face.bold }
			if intent.contains(.emphasized) { face = face.italic }
			var attributes: [NSAttributedString.Key: Any] = [.font: face, .foregroundColor: PlatformColor(run.swiftUI.foregroundColor ?? color)]
			if let link = run.link { attributes[.link] = link }
			if run.swiftUI.underlineStyle != nil { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
			result.append(NSAttributedString(string: String(styled[run.range].characters), attributes: attributes))
		}
		return result
	}

	/// Lines set as a paragraph of the conversation: their spacing, indents and the gap above.
	static func paragraph(spacing: CGFloat, indent: CGFloat = 0, hanging: CGFloat = 0, breaks: NSLineBreakMode = .byWordWrapping, alignment: NSTextAlignment = .natural) -> NSParagraphStyle {
		let style = NSMutableParagraphStyle()
		(style.lineSpacing, style.lineBreakMode, style.alignment) = (spacing, breaks, alignment)
		(style.firstLineHeadIndent, style.headIndent) = (indent, indent + hanging)
		if hanging > 0 { style.tabStops = [NSTextTab(textAlignment: .left, location: indent + hanging)] }
		return style
	}

	/// The last words of a text still being written fade in.
	static func drying(_ text: NSMutableAttributedString, color: Color) {
		var end = text.length
		for step in 0..<5 {
			let start = max(0, end - 7)
			guard start < end else { break }
			text.addAttribute(.foregroundColor, value: PlatformColor(color.opacity(0.22 + 0.15 * Double(step))), range: NSRange(location: start, length: end - start))
			end = start
		}
	}
}
