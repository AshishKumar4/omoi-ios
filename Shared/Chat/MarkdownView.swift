import OmpKit
import OmpRpc
import SwiftUI

struct MarkdownView: View, Equatable {
	nonisolated static func == (a: Self, b: Self) -> Bool { (a.text, a.isWet, a.size, a.fills, a.whole, a.source) == (b.text, b.isWet, b.size, b.fills, b.whole, b.source) && (a.clicked == nil) == (b.clicked == nil) }

	let text: String
	/// Still being written: the last words fade in.
	var isWet = false
	var size: CGFloat = 16.5
	/// As wide as there is room, or as its text.
	var fills = true
	/// All of it, where `text` is only the start.
	var whole: String?
	/// Whose text it is, when it is not the session's own.
	var source: String?
	/// A click on its text that selects nothing.
	var clicked: (@MainActor () -> Void)?
	#if os(iOS)
		/// Formulas are drawn on its pixels, in its light, within the room it has, once that is known: its own width where
		/// it fills that, else what it is told.
		@Environment(\.displayScale) private var displayScale
		@Environment(\.colorScheme) private var scheme
		@Environment(\.textRoom) private var textRoom
		@State private var width: CGFloat?
	#endif

	#if os(macOS)
		var body: some View {
			let parts = MacText.parts(of: text, isWet: isWet)
			VStack(alignment: .leading, spacing: 12) {
				ForEach(parts) { part in
					switch part {
					case .words(let blocks): MacText(blocks: blocks, isWet: isWet && part.id == parts.last?.id, size: size, fills: fills, source: source, clicked: clicked)
					case .block(let index, let block): MacBlock(block: block, index: index, size: size)
					}
				}
			}
			.frame(maxWidth: fills ? .infinity : nil, alignment: .leading)
			.commentsOnWhole(parts.flatMap(\.paths), behind: true)
		}
	#else
		var body: some View {
			let blocks = MarkdownBlock.blocks(of: text)
			VStack(alignment: .leading, spacing: 12) {
				ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
					view(of: block, isWet: isWet && index == blocks.count - 1).opensToRead(whole ?? text, block: index, from: source)
				}
			}
			.font(.text(size))
			.foregroundStyle(Color.ink)
			.frame(maxWidth: fills ? .infinity : nil, alignment: .leading)
			// The room its lines are laid out in: a formula wider than it is set smaller.
			.onGeometryChange(for: CGFloat.self, of: \.size.width) { if fills, abs($0 - (width ?? 0)) > 0.5 { width = $0 } }
		}
	#endif

	#if os(iOS)
		/// A line's words at `size` before the owner's choice of size, in `color`, `inset` from the edge of the room its
		/// text is laid out in, formulas drawn.
		private func words(_ styled: AttributedString, size: CGFloat, color: Color = .ink, inset: CGFloat = 0) -> Text {
			Self.words(styled, size: size * Look.shared.size, scale: displayScale, room: ((fills ? width : textRoom) ?? Formula.room) - inset, color: color, scheme: scheme)
		}

		@ViewBuilder private func view(of block: MarkdownBlock, isWet: Bool) -> some View {
			switch block {
			case .paragraph(let text): words(isWet ? Self.drying(Self.inline(text)) : Self.inline(text), size: size).lineSpacing(4.5)
			case .heading(let level, let text):
				let high = level < 2 ? size + 5 : level == 2 ? size + 2.5 : size + 0.5
				words(Self.inline(text), size: high, color: Self.heading(level)).font(.text(high, .bold)).foregroundStyle(Self.heading(level)).padding(.top, 7)
			case .item(let depth, let marker, let text):
				HStack(alignment: .firstTextBaseline, spacing: 9) {
					if marker == "•" { Circle().fill(Color.accent.opacity(depth > 0 ? 0.55 : 1)).frame(width: 5.5, height: 5.5).offset(y: -3) } else {
						Text(marker).font(.mono(size - 2.5, .semibold)).foregroundStyle(Color.accent).frame(minWidth: 19, alignment: .leading)
					}
					words(Self.inline(text), size: size, inset: CGFloat(depth) * 18 + 30).lineSpacing(3.5)
				}
				.padding(.leading, CGFloat(depth) * 18 + 2)
			case .quote(let text):
				words(Self.inline(text), size: size, color: .quiet, inset: 13).italic().lineSpacing(3.5).foregroundStyle(Color.quiet).padding(.leading, 13)
					.overlay(alignment: .leading) { Capsule().fill(Color.accent.opacity(0.7)).frame(width: 3) }
			case .code(let language, let code, let isNested): CodeBlock(language: language, code: code).padding(.leading, isNested ? 20 : 0)
			case .table(let rows, let trailing): TableView(rows: rows, trailing: trailing, size: size)
			case .picture(let path, let text): FilePicture(path: path, text: text)
			case .rule: Rectangle().fill(Color.hair).frame(height: 1).padding(.vertical, 4)
			case .math(let tex, let source): FormulaBlock(tex: tex, source: source, size: size).padding(.vertical, 2)
			}
		}

		private static func drying(_ text: AttributedString) -> AttributedString {
			var text = text
			let steps = 5
			var end = text.endIndex
			for step in 0..<steps {
				guard let start = text.characters.index(end, offsetBy: -7, limitedBy: text.startIndex) else { break }
				text[start..<end].foregroundColor = .ink.opacity(0.22 + 0.15 * Double(step))
				end = start
			}
			return text
		}
	#endif

	/// As in OMP's terminal: a hue for each depth.
	static func heading(_ level: UInt32) -> Color { .of(level < 2 ? .magenta : level == 2 ? .yellow : .blue2) }

	/// Emphasis, code, links and formulas in the colors OMP's terminal gives them, as the shared core reads the line. A
	/// file of the computer that a link names, or code written as a file's name, is a link of its own (`FileLink`): a
	/// click opens it beside the conversation. A formula keeps its TeX as written and is set as code, as it shows where
	/// it is not drawn (`FormulaKey`).
	static func inline(_ text: String, codeSize: CGFloat = 14) -> AttributedString {
		var styled = AttributedString()
		for (index, run) in inlineRuns(text: text).enumerated() {
			var part = AttributedString(run.text)
			var intent: InlinePresentationIntent = []
			if run.strong { intent.insert(.stronglyEmphasized) }
			if run.emphasis { intent.insert(.emphasized) }
			if run.code || run.tex != nil { intent.insert(.code) }
			if run.strike { intent.insert(.strikethrough) }
			if !intent.isEmpty { part.inlinePresentationIntent = intent }
			let file = run.file.map { FileLink($0, isFound: !run.fileIsLink) }
			if let tex = run.tex {
				part[FormulaKey.self] = InlineFormula(tex: tex, isDisplay: run.isDisplay, run: index)
				part.font = .mono(codeSize)
				part.foregroundColor = .of(.green)
				// In a link's words, it leads where they lead.
				part.link = run.link.flatMap(URL.init(string:)) ?? file?.url
			} else if let link = run.link.flatMap(URL.init(string:)) {
				part.link = link
				part.foregroundColor = .of(.link)
				part.underlineStyle = .single
			} else if run.code || file != nil {
				if run.code { part.font = .mono(codeSize) }
				part.foregroundColor = .of(.green)
				part.link = file?.url
				if file != nil { part.underlineStyle = .single }
			} else if run.strong || run.emphasis {
				part.foregroundColor = .of(.magenta)
			}
			styled += part
		}
		return styled
	}

	#if os(iOS)
		/// A line's words as SwiftUI sets them, `size` points high, each formula drawn where it stands on the line's
		/// baseline, in the text's own color (`color`, as `scheme` has it, where TeX asked for tints). One wider than
		/// `room` is set smaller to fit it; one that would be too small so, or that a link's words hold (a picture in a
		/// text leads nowhere), or that cannot be drawn, stays as it was written.
		static func words(_ styled: AttributedString, size: CGFloat, scale: CGFloat, room: CGFloat, color: Color, scheme: ColorScheme) -> Text {
			var (text, plain) = (Text(verbatim: ""), AttributedString())
			for run in styled.runs {
				var fits: (formula: Formula, em: CGFloat, image: CGImage)?
				if let written = run[FormulaKey.self], run.link == nil, let formula = Formula.of(written.tex, display: false) {
					let em = size * min(1, room / max(formula.width * size, 1))
					if em >= size * Formula.least, let image = formula.image(tex: written.tex, em: em, scale: scale, color: color, scheme: scheme) { fits = (formula, em, image) }
				}
				guard let fits else {
					plain += styled[run.range]
					continue
				}
				if !plain.characters.isEmpty { text = Text("\(text)\(Text(plain))") }
				plain = AttributedString()
				let drawn = Image(fits.image, scale: scale, label: Text(String(styled[run.range].characters)))
				text = Text("\(text)\(Text(fits.formula.tints.isEmpty ? drawn.renderingMode(.template) : drawn.renderingMode(.original)).baselineOffset(-fits.formula.depth * fits.em))")
			}
			return plain.characters.isEmpty ? text : Text("\(text)\(Text(plain))")
		}
	#endif
}

private struct CodeBlock: View {
	let language: String
	let code: String
	#if os(macOS)
		/// Where its lines stand in the conversation, to select them.
		var key: PieceKey?
	#endif
	@State private var copied = false
	@State private var isOpen = false
	@Environment(\.reveal) private var reveal

	private static let few = 18

	/// What a block shows, worked out once for its code and language: its body is asked again and again, and working
	/// this out and painting the code were most of what a row of long code cost (measure's sample of it).
	private struct Shape {
		let lines: Int
		/// Commands and plain text break into the next line. Code does not, nor what is drawn with characters.
		let breaks: Bool
		/// Lines of a drawing have to touch.
		let spacing: CGFloat
		/// Its first lines, where it is long.
		let start: String
	}

	@MainActor private static let shapes = Remembered<Shape>()

	@MainActor private static func shape(of code: String, language: String) -> Shape {
		shapes(language + "\u{0}" + code) {
			let lines = code.count { $0 == "\n" } + 1
			let isText = ["", "text", "txt", "sh", "bash", "shell", "zsh", "console", "markdown", "md"].contains(language.lowercased())
			return Shape(
				lines: lines,
				breaks: isText && !code.contains(/[│├└┌┐┘┤─━═║╔╗]|\S {3,}\S/),
				spacing: code.contains(/[│║]/) ? 0 : 2.5,
				start: lines <= few + 4 ? code : code.split(separator: "\n", omittingEmptySubsequences: false).prefix(few).joined(separator: "\n"))
		}
	}

	var body: some View {
		let shape = Self.shape(of: code, language: language)
		let lines = shape.lines
		let shown = isOpen ? code : shape.start
		VStack(alignment: .leading, spacing: 0) {
			HStack {
				Text(language.isEmpty ? "text" : language).font(.mono(11.5, .semibold)).foregroundStyle(Color.faint)
				Spacer()
				Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "square.on.square") {
					Platform.copy(code)
					copied = true
				}
				.font(.text(12, .semibold)).foregroundStyle(copied ? Color.good : .faint).labelStyle(TightLabel()).buttonStyle(.plain)
			}
			.padding(.horizontal, 12)
			.frame(height: 32)
			.background(Color.raised.opacity(0.6))
			let spacing = shape.spacing
			#if os(macOS)
				let letters = Self.letters(shown, language: language, spacing: spacing)
				PlacedTexts { [key = key ?? PieceKey(row: "", path: [])] in Self.placed(letters, key: key, breaks: shape.breaks, in: $0) }
			#else
				let text = Text(Self.paint(shown, language: language)).font(.code).lineSpacing(spacing).padding(12)
				if shape.breaks { text.frame(maxWidth: .infinity, alignment: .leading) } else { ScrollView(.horizontal) { text.fixedSize() }.scrollIndicators(.hidden).fadesAtSide() }
			#endif
			if shown.count < code.count {
				Button("Show all \(lines) lines") { reveal { isOpen = true } }.font(.text(13, .semibold)).foregroundStyle(Color.accent).buttonStyle(.plain).padding([.horizontal, .bottom], 12)
			}
		}
		.surface(radius: 14)
	}

	#if os(macOS)
		@MainActor private static let lettered = Remembered<NSAttributedString>()

		/// The code painted and set, once for its words, language and spacing.
		@MainActor static func letters(_ code: String, language: String, spacing: CGFloat) -> NSAttributedString {
			lettered("\(language)\u{0}\(spacing)\u{0}\(Look.shared.themes)\u{0}\(Look.shared.size)\u{0}\(code)") {
				let text = Lettering.letters(code.painted(as: Language(language)), font: Lettering.mono(12.5), color: .ink, codeSize: 12.5)
				text.addAttribute(.paragraphStyle, value: Lettering.paragraph(spacing: spacing, breaks: .byCharWrapping), range: NSRange(location: 0, length: text.length))
				return text
			}
		}

		/// The code in the room it has: all of a line that does not break scrolls into sight.
		@MainActor private static func placed(_ letters: NSAttributedString, key: PieceKey, breaks: Bool, in room: CGFloat) -> Placement {
			let set = Measurer.room(of: letters, width: breaks ? room - 24 : nil).size
			// A line set in exactly its own width can break by a rounding.
			let frame = CGRect(x: 12, y: 12, width: breaks ? room - 24 : set.width + 2, height: set.height)
			let cell = Placement.Cell(key: key, text: letters, source: "the code", frame: frame)
			let (size, whole) = (CGSize(width: room, height: set.height + 24), CGSize(width: frame.maxX + 12, height: set.height + 24))
			return whole.width <= room ? Placement(cells: [cell], size: size) : Placement(cells: [], size: size, rest: (0, Placement(cells: [cell], size: whole)))
		}
	#else
		@MainActor private static let paints = Remembered<AttributedString>()

		/// The code painted, once for its words and language.
		@MainActor static func paint(_ code: String, language: String) -> AttributedString {
			paints(language + "\u{0}" + code) { code.painted(as: Language(language)) }
		}
	#endif
}

#if os(macOS)
	/// The words of a text between its tables and code, as the Mac shows them: one view that places every paragraph,
	/// heading, item and quote, each a piece selected with all the others.
	private struct MacText: View {
		/// A stretch of words, or a block with a view of its own.
		enum Part: Identifiable {
			case words([(index: Int, block: MarkdownBlock)])
			case block(Int, MarkdownBlock)

			var id: Int {
				switch self {
				case .words(let blocks): blocks[0].index
				case .block(let index, _): index
				}
			}

			/// Where its texts stand in their row: each block, or each cell of a table.
			var paths: [[Int]] {
				switch self {
				case .words(let blocks): blocks.map { [$0.index] }
				case .block(let index, .table(let rows, _)): rows.enumerated().flatMap { line, cells in cells.indices.map { [index, line, $0] } }
				case .block(let index, _): [[index]]
				}
			}
		}

		let blocks: [(index: Int, block: MarkdownBlock)]
		let isWet: Bool
		let size: CGFloat
		let fills: Bool
		let source: String?
		let clicked: (@MainActor () -> Void)?
		@Environment(\.row) private var row

		private static let kept = Remembered<[Part]>()
		private static let letters = Remembered<NSAttributedString>()

		/// What is written now changes with every word, and is not kept.
		static func parts(of text: String, isWet: Bool) -> [Part] { isWet ? split(text) : kept(text) { split(text) } }

		private static func split(_ text: String) -> [Part] {
			var parts: [Part] = []
			for (index, block) in MarkdownBlock.blocks(of: text).enumerated() {
				switch block {
				case .code, .table, .picture, .math: parts.append(.block(index, block))
				default:
					if case .words(let blocks)? = parts.last { parts[parts.count - 1] = .words(blocks + [(index, block)]) } else { parts.append(.words([(index, block)])) }
				}
			}
			return parts
		}

		var body: some View {
			// Read here, so that another size or theme sets the words anew.
			let look = "\(size)\u{0}\(Look.shared.size)\u{0}\(Look.shared.themes)"
			PlacedTexts(clicked: clicked) { place(in: $0, look: look) }
		}

		private func place(in room: CGFloat, look: String) -> Placement {
			var (cells, marks): ([Placement.Cell], [Placement.Mark]) = ([], [])
			var (y, widest): (CGFloat, CGFloat) = (0, 0)
			/// A text from `x` on, set as its `kind` of block is; it is as high as it says.
			func set(_ index: Int, _ kind: String, _ styled: String, _ font: NSFont, color: Color = .ink, spacing: CGFloat, x: CGFloat = 0) -> CGFloat {
				func made() -> NSMutableAttributedString {
					let letters = Lettering.letters(MarkdownView.inline(styled), font: font, color: color)
					letters.addAttribute(.paragraphStyle, value: Lettering.paragraph(spacing: spacing), range: NSRange(location: 0, length: letters.length))
					return letters
				}
				let letters: NSAttributedString
				if isWet, index == blocks.last?.index {
					// The only one that changes with every word.
					let wet = made()
					Lettering.drying(wet, color: color)
					letters = wet
				} else {
					letters = Self.letters("\(kind)\u{0}\(look)\u{0}\(styled)", make: made)
				}
				let needs = Measurer.room(of: letters, width: max(40, room - x)).size
				cells.append(.init(key: PieceKey(row: row ?? "", path: [index]), text: letters, source: source, frame: CGRect(x: x, y: y, width: max(40, room - x), height: needs.height)))
				widest = max(widest, x + needs.width)
				return needs.height
			}
			for (position, (index, block)) in blocks.enumerated() {
				if position > 0 { y += 12 }
				switch block {
				case .paragraph(let text): y += set(index, "paragraph", text, Lettering.text(size), spacing: 4.5)
				case .heading(let level, let text):
					y += 7
					y += set(index, "heading \(level)", text, Lettering.text(level < 2 ? size + 5 : level == 2 ? size + 2.5 : size + 0.5, .bold), color: MarkdownView.heading(level), spacing: 4.5)
				case .item(let depth, let marker, let text):
					let left = CGFloat(depth) * 18 + 2
					let line = Lettering.text(size).ascender - Lettering.text(size).descender
					var x = left + 5.5
					if marker == "•" { marks.append(.dot(CGRect(x: left, y: y + (line - 5.5) / 2, width: 5.5, height: 5.5), .accent.opacity(depth > 0 ? 0.55 : 1))) } else {
						let label = NSAttributedString(string: marker, attributes: [.font: Lettering.mono(size - 2.5, .semibold), .foregroundColor: NSColor(Color.accent)])
						marks.append(.label(label, CGPoint(x: left, y: y + 2)))
						x = left + max(19, ceil(label.size().width))
					}
					y += max(line, set(index, "item", text, Lettering.text(size), spacing: 3.5, x: x + 9))
				case .quote(let text):
					let height = set(index, "quote", text, Lettering.text(size).italic, color: .quiet, spacing: 3.5, x: 13)
					marks.append(.bar(CGRect(x: 0, y: y, width: 3, height: height), .accent.opacity(0.7)))
					y += height
				case .rule:
					marks.append(.bar(CGRect(x: 0, y: y + 4, width: room, height: 1), .hair))
					y += 9
				// They have views of their own.
				case .code, .table, .picture, .math: break
				}
			}
			guard !fills else { return Placement(cells: cells, marks: marks, size: CGSize(width: room, height: y)) }
			// As wide as its longest line: a short message hugs its words.
			for index in cells.indices { cells[index].frame.size.width = widest - cells[index].frame.minX }
			return Placement(cells: cells, marks: marks, size: CGSize(width: widest, height: y))
		}
	}

	/// A block of the conversation with more than words to it.
	private struct MacBlock: View {
		let block: MarkdownBlock
		let index: Int
		let size: CGFloat
		@Environment(\.row) private var row

		var body: some View {
			switch block {
			case .code(let language, let code, let isNested):
				CodeBlock(language: language, code: code, key: PieceKey(row: row ?? "", path: [index])).padding(.leading, isNested ? 20 : 0).commentsOnWhole([[index]])
			case .table(let rows, let trailing):
				TableView(rows: rows, trailing: trailing, size: size, block: index).commentsOnWhole(MacText.Part.block(index, block).paths)
			case .picture(let path, let text): FilePicture(path: path, text: text)
			case .math(let tex, let source): MathBlock(tex: tex, source: source, size: size, key: PieceKey(row: row ?? "", path: [index])).commentsOnWhole([[index]])
			default: EmptyView()
			}
		}
	}
#endif

#if os(macOS)
	/// A formula on lines of its own, in the room of the conversation: as wide as it is, a little smaller where it is a
	/// little too wide, and moving sideways where it is wider. It is a piece of the conversation as a paragraph is: what
	/// is selected over it copies its TeX as written.
	private struct MathBlock: View {
		let tex: String
		let source: String
		let size: CGFloat
		let key: PieceKey

		@MainActor private static let letters = Remembered<NSAttributedString>()

		var body: some View {
			// Read here, so that another size or theme sets it anew.
			let look = "\(size)\u{0}\(Look.shared.size)\u{0}\(Look.shared.themes)"
			// By all of it as written: what is copied of it.
			let letters = Self.letters("\(look)\u{0}\(source)") {
				let font = Lettering.text(size)
				let letter = Formula.of(tex, display: true).map { $0.letter(source: source, font: font, color: .ink) }
					?? Lettering.letters(AttributedString(source), font: Lettering.mono(size - 2.5), color: .of(.green))
				let centered = NSMutableAttributedString(attributedString: letter)
				centered.addAttribute(.paragraphStyle, value: Lettering.paragraph(spacing: 0, alignment: letter.length == 1 ? .center : .natural), range: NSRange(location: 0, length: centered.length))
				return centered
			}
			PlacedTexts { [key] in Self.placed(letters, key: key, in: $0) }
		}

		/// In the room, where it fits at the least size a formula is shrunk to; else all of it, moving sideways.
		private static func placed(_ letters: NSAttributedString, key: PieceKey, in room: CGFloat) -> Placement {
			let whole = Measurer.room(of: letters, width: nil).size
			let (above, below): (CGFloat, CGFloat) = (4, 4)
			if whole.width * Formula.least <= room {
				let set = Measurer.room(of: letters, width: room).size
				let cell = Placement.Cell(key: key, text: letters, source: nil, frame: CGRect(x: 0, y: above, width: room, height: set.height))
				return Placement(cells: [cell], size: CGSize(width: room, height: set.height + above + below))
			}
			// A line set in exactly its own width can break by a rounding.
			let cell = Placement.Cell(key: key, text: letters, source: nil, frame: CGRect(x: 0, y: above, width: whole.width + 2, height: whole.height))
			let size = CGSize(width: room, height: whole.height + above + below)
			return Placement(cells: [], size: size, rest: (0, Placement(cells: [cell], size: CGSize(width: whole.width + 2, height: size.height))))
		}
	}
#endif

extension EnvironmentValues {
	#if os(iOS)
		/// How wide a text may get that is no wider than its words: its own width does not say.
		@Entry var textRoom: CGFloat?
	#endif
	/// Binds where a text goes back to the message field: called when the work begins (the change of a waiting message),
	/// it gives the way into the field of the conversation shown then, which a text later takes, whatever shows by then.
	@Entry var keepsInField: (@MainActor () -> @MainActor (String) -> Void)?
}

/// A waiting message asked to open for a change from elsewhere: ↑ in an empty message field.
@MainActor @Observable final class WaitingEdits {
	static let shared = WaitingEdits()
	var asked: Pending.ID?

	/// The newest message the PC holds opens, if there is one.
	func askLast(in session: Session) -> Bool {
		guard let last = session.outbox.last(where: { $0.isTaken && $0.problem == nil && session.canEdit($0.id) }) else { return false }
		asked = last.id
		return true
	}
}

/// A message on its way: it waits for the PC, or was refused. One the PC holds can be changed in its place before the agent
/// reads it: a double click, Edit in its menu or ↑ in an empty message field make it a field, Return saves, Esc leaves it
/// as it was (CONTRACT 3e).
struct PendingView: View {
	let message: Pending
	let session: Session
	@State private var edit = WaitingEdit()
	@State private var takenBack: String?
	@Environment(\.keepsInField) private var keepsInField

	private var canChange: Bool { message.isTaken && message.problem == nil && session.canEdit(message.id) }
	private var canTakeBack: Bool { session.canTakeBack(message.id) }
	/// Where it stands in the PC's line, where the PC tells it by number.
	private var place: FollowWaiting? { session.status.waiting?.first { $0.submission == message.id } }

	/// What becomes of it now, in a few words.
	private var state: String {
		if message.editing != nil { return "Changing…" }
		// The PC tells its line by number (no line when nothing waits) and it is not in it, though not written down yet:
		// the agent has it.
		if message.isTaken, session.canEditWaiting || session.canRemoveWaiting, place == nil { return "The agent has it" }
		if let place { return (place.kind == .followUp ? "After this" : "Next") + ", waits for the agent" }
		return message.isTaken ? "On your PC, waits for the agent" : session.isCurrent ? "Sending" : "Waits for your PC"
	}

	var body: some View {
		VStack(alignment: .trailing, spacing: 6) {
			if edit.text != nil {
				WaitingField(edit: edit) { edit.save(message.id, from: message.text, in: session) }
			} else {
				// A change on its way shows as it will be.
				PromptBubble(prompt: Turn.Prompt(text: message.editing?.text ?? message.text, images: UInt32(message.images.count)), isPlain: true).opacity(0.6)
					.contentShape(.rect)
					.onTapGesture(count: 2) { if canChange { change() } }
					.contextMenu {
						if canChange { Button("Edit", systemImage: "pencil", action: change) }
						if canTakeBack { Button("Take Back", systemImage: "xmark.circle", action: takeBack) }
					}
					.help(canChange ? "Double-click to change it before the agent reads it" : "")
					.onChange(of: WaitingEdits.shared.asked) { _, asked in
						guard asked == message.id else { return }
						WaitingEdits.shared.asked = nil
						if canChange { change() }
					}
			}
			if let outcome = edit.outcome ?? takenBack { Text(outcome).font(.meta).foregroundStyle(Color.quiet) }
			if message.asks {
				// It goes again only when the owner says so: once more could be twice.
				Text(message.isTakenBack ? "Taken back at the terminal." : "It may not have reached your PC.").font(.meta).foregroundStyle(Color.quiet)
				HStack(spacing: 18) {
					Button("Discard") { session.discard(message.id) }.foregroundStyle(Color.quiet)
					Button("Send again") { session.retry(message.id) }.bold().foregroundStyle(Color.accent)
				}
				.font(.meta)
			} else if let problem = message.problem {
				Text(problem).font(.meta).foregroundStyle(Color.bad)
				HStack(spacing: 18) {
					Button("Discard") { session.discard(message.id) }.foregroundStyle(Color.quiet)
					Button("Try again") { session.retry(message.id) }.bold().foregroundStyle(Color.accent)
				}
				.font(.meta)
			} else if let waits = message.waits {
				// Not sent while it cannot be noted: after a restart it would be lost, or go out a second time.
				Text("Not sent yet: \(waits)").font(.meta).foregroundStyle(message.isStarting ? Color.quiet : Color.bad)
			} else {
				HStack(spacing: 8) {
					Label(state, systemImage: "clock").font(.text(12.5)).foregroundStyle(Color.faint)
					if canTakeBack {
						Button("Take back", systemImage: "xmark.circle.fill", action: takeBack).labelStyle(.iconOnly).font(.text(12.5)).foregroundStyle(Color.faint).buttonStyle(.plain)
					}
				}
			}
		}
		.frame(maxWidth: .infinity, alignment: .trailing)
		// A change not sent yet goes back to its message field when the message cannot be changed any more, or goes.
		.onChange(of: canChange) { if !canChange { edit.left() } }
		.onDisappear { edit.left() }
	}

	private func change() { edit.begin(message.text, keep: keepsInField?()) }

	/// By its number: its words come back to the message field (editsNotTaken), so this says only what went otherwise.
	private func takeBack() {
		Task {
			do {
				if try await !session.takeBack(message.id) { takenBack = "The agent has it already." }
			} catch {
				takenBack = "Not taken back: \(error.localizedDescription)"
			}
		}
	}
}

/// A waiting message as a field in its place (CONTRACT 3e): Return saves, Esc and Cancel leave it as it was. It stays
/// until the PC answered.
struct WaitingField: View {
	let edit: WaitingEdit
	let save: () -> Void
	@FocusState private var isFocused: Bool

	var body: some View {
		VStack(alignment: .trailing, spacing: 6) {
			TextField("Message", text: Binding(get: { edit.text ?? "" }, set: { edit.text = $0 }), axis: .vertical)
				.lineLimit(1...12)
				.textFieldStyle(.plain)
				.font(.reading)
				.focused($isFocused)
				.disabled(edit.isSending)
				.onSubmit(save)
				#if os(macOS)
					.onExitCommand(perform: edit.cancel)
				#endif
				.padding(.horizontal, 16)
				.padding(.vertical, 11)
				.background(Color.accent.opacity(0.16), in: .rect(cornerRadius: 20, style: .continuous))
				.overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.accent.opacity(0.6), lineWidth: 1) }
				.onAppear { isFocused = true }
			HStack(spacing: 18) {
				Button("Cancel", action: edit.cancel).foregroundStyle(Color.quiet)
				Button("Save", action: save).bold().foregroundStyle(Color.accent)
			}
			.font(.meta)
			.buttonStyle(.plain)
			.disabled(edit.isSending)
		}
	}
}

/// The change of one waiting message, from its first letter to the PC's answer (CONTRACT 3e). Where its text goes back
/// to when it comes too late is bound when it begins; the field stays until the answer, and keeps its text when the
/// change fails. A change whose message goes before it is sent goes back to its message field.
@MainActor @Observable final class WaitingEdit {
	/// What the field holds, while it is open.
	var text: String?
	private(set) var isSending = false
	private(set) var outcome: String?
	@ObservationIgnored private var keep: (@MainActor (String) -> Void)?
	/// What it said when the change began.
	@ObservationIgnored private var original = ""

	func begin(_ text: String, keep: (@MainActor (String) -> Void)?) { (self.text, original, outcome, self.keep) = (text, text, nil, keep) }

	func cancel() { if !isSending { text = nil } }

	/// The message cannot be changed any more: a change never sent goes back to its field from here; nothing goes back for
	/// a field that was opened and not changed.
	func left() {
		guard let text, !isSending else { return }
		self.text = nil
		let new = text.trimmingCharacters(in: .whitespacesAndNewlines)
		if new != original.trimmingCharacters(in: .whitespacesAndNewlines) { give(new) }
	}

	func save(_ submission: String, from old: String, in session: Session) {
		guard let written = text, !isSending else { return }
		let new = written.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !new.isEmpty, new != old else { return text = nil }
		isSending = true
		Task { [self] in
			defer { isSending = false }
			// A change that went is the session's: it settles it, and gives back what did not take (editsNotTaken).
			do {
				let isChanged = try await session.edit(submission, to: new)
				text = nil
				if !isChanged { outcome = "Too late: your change goes back into the message field." }
			} catch {
				let isHeld = session.outbox.contains { $0.id == submission && $0.editing != nil }
				let isGivenBack = session.editsNotTaken.contains { $0.submission == submission }
				if isGivenBack || isHeld { text = nil }
				// Refused before it went, or not written down: the change is still here, in the field.
				outcome = "Not changed: \(error.localizedDescription)" + (isGivenBack ? " Your change goes back into the message field." : "")
			}
		}
	}

	private func give(_ new: String) {
		guard !new.isEmpty else { return }
		keep?(new)
	}
}
