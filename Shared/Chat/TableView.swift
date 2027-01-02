import SwiftUI

/// A table on a phone. One that fits is a table, its columns as wide as their text asks. One of long texts in many
/// columns turns into a list with an entry for each row; one of many short values scrolls beside its first column.
struct TableView: View {
	let rows: [[String]]
	/// The columns set to the right.
	let trailing: [UInt32]
	let size: CGFloat
	/// Its place among the blocks of its text.
	var block = 0
	#if os(macOS)
		@Environment(\.row) private var row
	#else
		@State private var room = Self.usualRoom
		/// Formulas are drawn on its pixels, in its light.
		@Environment(\.displayScale) private var displayScale
		@Environment(\.colorScheme) private var scheme
	#endif
	@Environment(\.dynamicTypeSize) private var textSize

	private enum Shape { case grid([CGFloat]), entries, scroll([CGFloat]) }

	private static let side: CGFloat = 10
	#if os(iOS)
		/// The room it has before it is measured.
		private static var usualRoom: CGFloat {
			let screen = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen.bounds.width }.first ?? 402
			return screen - Stage.side * 2
		}
	#endif

	private var columns: Int { rows.map(\.count).max() ?? 0 }

	#if os(macOS)
		var body: some View {
			// What the layout is made with, read here: a change of it shows.
			let _ = (Look.shared.themes, Look.shared.size)
			PlacedTexts { layout(in: $0) }
				.surface(radius: 14)
				.frame(maxWidth: .infinity, alignment: .leading)
		}
	#else
		var body: some View {
			Group {
				switch shape(in: room) {
				case .grid(let widths): grid(widths)
				case .entries: entries
				case .scroll(let widths): scroll(widths)
				}
			}
			.surface(radius: 14)
			.frame(maxWidth: .infinity, alignment: .leading)
			.onGeometryChange(for: CGFloat.self, of: \.size.width) { if abs($0 - room) > 1 { room = $0 } }
		}
	#endif

	// MARK: Shape

	/// How wide each column's words are: all of a line (`whole`) and its longest word (`least`).
	private struct Widths {
		let whole: [CGFloat]
		let least: [CGFloat]
	}

	@MainActor private static let measured = Remembered<Widths>()

	/// Measured once for its cells and the size of its letters: its body is asked again and again (once more for each
	/// new room), and measuring every cell's words was a quarter of what a row with a table cost (measure's sample of it).
	private var widths: Widths {
		let look = Look.shared.size
		return Self.measured("\(size)\u{0}\(look)\u{0}" + rows.map { $0.joined(separator: "\u{1}") }.joined(separator: "\u{2}")) { measure(look: look) }
	}

	private func measure(look: CGFloat) -> Widths {
		let font = PlatformFont.systemFont(ofSize: (size - 2) * look, weight: .medium)
		func width(_ text: some StringProtocol) -> CGFloat { ceil((String(text) as NSString).size(withAttributes: [.font: font]).width) }
		var whole = [CGFloat](repeating: 0, count: columns)
		var least = whole
		for row in rows {
			for (column, cell) in row.enumerated() {
				// Code is set in a wider face.
				let stretch = cell.contains("`") ? 1.14 : 1.03
				// A formula is as wide as it is drawn, and breaks nowhere.
				let styled = MarkdownView.inline(cell)
				var (lines, drawn): ([Substring], CGFloat) = ([], 0)
				var words: [CGFloat] = []
				for run in styled.runs {
					if let written = run[FormulaKey.self], let formula = Formula.of(written.tex, display: false) {
						let wide = formula.width * (size - 2) * look
						drawn += wide
						words.append(wide)
					} else {
						lines += String(styled[run.range].characters).split(whereSeparator: \.isNewline)
					}
				}
				whole[column] = max(whole[column], (lines.map(width).max() ?? 0) * stretch + drawn)
				let word = lines.flatMap { $0.split(whereSeparator: { " /_-.,".contains($0) }) }.map { width($0) * stretch }.max() ?? 0
				least[column] = max(least[column], min(max(word, words.max() ?? 0) + 5, 130))
			}
		}
		return Widths(whole: whole, least: least)
	}

	private func shape(in room: CGFloat) -> Shape {
		let widths = self.widths
		let (whole, least) = (widths.whole, widths.least)
		let free = room - CGFloat(columns) * Self.side * 2
		if whole.reduce(0, +) <= free { return .grid(whole) }
		if least.reduce(0, +) <= free {
			let widths = Self.share(free, whole: whole, least: least)
			let lines = zip(whole, widths).map { $0 / $1 }.max() ?? 1
			if lines <= (columns == 2 ? 14 : 5.5) { return .grid(widths) }
		}
		return whole.max() ?? 0 <= 150 && columns > 3 ? .scroll(whole) : .entries
	}

	/// Narrow columns get all they ask for; the others share what is left by how much they have to say.
	private static func share(_ free: CGFloat, whole: [CGFloat], least: [CGFloat]) -> [CGFloat] {
		var widths = least
		var open = Set(widths.indices)
		var left = free - least.reduce(0, +)
		while left > 1, !open.isEmpty {
			let wants = open.reduce(0) { $0 + sqrt(whole[$1] - widths[$1]) }
			guard wants > 0 else { break }
			var given: CGFloat = 0
			for column in open {
				let part = min(left * sqrt(whole[column] - widths[column]) / wants, whole[column] - widths[column])
				widths[column] += part
				given += part
				if whole[column] - widths[column] < 0.5 { open.remove(column) }
			}
			left -= given
			if given < 0.5 { break }
		}
		return widths
	}

	#if os(macOS)
		// MARK: Laid out

		@MainActor private static let layouts = Remembered<Placement>()

		/// The table in a room of that width, worked out once for its words, the room, the size of its letters and the theme.
		private func layout(in room: CGFloat) -> Placement {
			let look = Look.shared
			let key = "\(row ?? "")\u{0}\(block)\u{0}\(room)\u{0}\(size)\u{0}\(look.size)\u{0}\(look.themes)\u{0}" + rows.map { $0.joined(separator: "\u{1}") }.joined(separator: "\u{2}")
			return Self.layouts(key) {
				switch shape(in: room) {
				case .grid(let widths): return grid(widths, columns: Array(widths.indices)).layout
				case .entries: return entries(in: room)
				case .scroll(let widths):
					// Lines of one height at both sides: every cell is one line.
					let first = grid(widths, columns: [0])
					let rest = grid(widths, columns: Array(widths.indices.dropFirst()), heights: first.heights)
					let from = first.layout.size.width
					return Placement(cells: first.layout.cells, lines: first.layout.lines, head: first.layout.head, size: CGSize(width: min(room, from + rest.layout.size.width), height: first.layout.size.height), rest: (from, rest.layout))
				}
			}
		}

		private func letters(_ text: String, isHead: Bool, isRight: Bool) -> NSAttributedString {
			let letters = Lettering.letters(MarkdownView.inline(text, codeSize: size - 3.5), font: Lettering.text(size - 2, isHead ? .semibold : .regular), color: isHead ? .of(.yellow) : .ink, codeSize: size - 3.5)
			letters.addAttribute(.paragraphStyle, value: Lettering.paragraph(spacing: 2.5, alignment: isRight ? .right : .natural), range: NSRange(location: 0, length: letters.length))
			return letters
		}

		/// Columns side by side, the cells of a line on one baseline.
		private func grid(_ widths: [CGFloat], columns: [Int], heights known: [CGFloat]? = nil) -> (layout: Placement, heights: [CGFloat]) {
			var (cells, lines, heights): ([Placement.Cell], [CGFloat], [CGFloat]) = ([], [], [])
			var y: CGFloat = 0
			for (index, line) in rows.enumerated() {
				let set = columns.map { column in
					let text = letters(column < line.count ? line[column] : "", isHead: index == 0, isRight: trailing.contains(UInt32(column)))
					return (column, text, Measurer.room(of: text, width: widths[column]))
				}
				let base = set.map(\.2.baseline).max() ?? 0
				let height = known?[index] ?? 16 + (set.map { base - $0.2.baseline + $0.2.size.height }.max() ?? 0)
				var x: CGFloat = 0
				for (column, text, room) in set {
					cells.append(.init(key: PieceKey(row: row ?? "", path: [block, index, column]), text: text, frame: CGRect(x: x + Self.side, y: y + 8 + base - room.baseline, width: widths[column], height: room.size.height)))
					x += widths[column] + Self.side * 2
				}
				if index > 1 { lines.append(y) }
				heights.append(height)
				y += height
			}
			let width = columns.reduce(0) { $0 + widths[$1] + Self.side * 2 }
			return (Placement(cells: cells, lines: lines, head: heights.first ?? 0, size: CGSize(width: width, height: y)), heights)
		}

		/// An entry for each row: its first cell as the title, the others below, each after the name of its column.
		private func entries(in room: CGFloat) -> Placement {
			var (cells, lines): ([Placement.Cell], [CGFloat]) = ([], [])
			var y: CGFloat = 0
			let width = room - 26
			for (index, line) in rows.enumerated().dropFirst() {
				if index > 1 { lines.append(y) }
				y += 11
				var isFirst = true
				func add(_ text: NSAttributedString, column: Int) {
					if !isFirst { y += 5 }
					isFirst = false
					let height = Measurer.room(of: text, width: width).size.height
					cells.append(.init(key: PieceKey(row: row ?? "", path: [block, index, column]), text: text, frame: CGRect(x: 13, y: y, width: width, height: height)))
					y += height
				}
				for (column, value) in line.enumerated() where !value.isEmpty {
					if column == 0 {
						add(Lettering.letters(MarkdownView.inline(value, codeSize: size - 2.5), font: Lettering.text(size - 1, .bold), color: .ink, codeSize: size - 2.5), column: 0)
					} else {
						let letters = Lettering.letters(MarkdownView.inline(column < rows[0].count ? rows[0][column] : "", codeSize: size - 4), font: Lettering.text(size - 3.5, .semibold), color: .of(.yellow), codeSize: size - 4)
						letters.append(NSAttributedString(string: "  "))
						letters.append(Lettering.letters(MarkdownView.inline(value, codeSize: size - 3.5), font: Lettering.text(size - 2), color: .ink, codeSize: size - 3.5))
						letters.addAttribute(.paragraphStyle, value: Lettering.paragraph(spacing: 3), range: NSRange(location: 0, length: letters.length))
						add(letters, column: column)
					}
				}
				y += 11
			}
			return Placement(cells: cells, lines: lines, head: 0, size: CGSize(width: room, height: y))
		}
	#else
		// MARK: Table

		private func grid(_ widths: [CGFloat]) -> some View {
			VStack(alignment: .leading, spacing: 0) {
				ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
					line(row, index: index, columns: Array(widths.indices), widths: widths)
				}
			}
		}

		private func line(_ row: [String], index: Int, columns: [Int], widths: [CGFloat], isOneLine: Bool = false) -> some View {
			HStack(alignment: .firstTextBaseline, spacing: 0) {
				ForEach(columns, id: \.self) { column in
					let isRight = trailing.contains(UInt32(column))
					cell(column < row.count ? row[column] : "", isHead: index == 0, isOneLine: isOneLine, isRight: isRight, width: widths[column])
						.frame(width: widths[column], alignment: isRight ? .trailing : .leading)
						.padding(.horizontal, Self.side)
				}
			}
			.padding(.vertical, 8)
			.background(index == 0 ? Color.raised : .clear)
			.overlay(alignment: .top) { if index > 1 { Rectangle().fill(Color.hair).frame(height: 0.7) } }
		}

		/// A cell's words, `size` points high before the owner's choice of size, in `color`, formulas drawn within
		/// `room`.
		private func words(_ text: String, codeSize: CGFloat, size: CGFloat, color: Color = .ink, room: CGFloat? = nil) -> Text {
			MarkdownView.words(MarkdownView.inline(text, codeSize: codeSize), size: size * Look.shared.size, scale: displayScale, room: room ?? Formula.room - 26, color: color, scheme: scheme)
		}

		private func cell(_ text: String, isHead: Bool, isOneLine: Bool, isRight: Bool, width: CGFloat) -> some View {
			words(text, codeSize: size - 3.5, size: size - 2, color: isHead ? .of(.yellow) : .ink, room: width).font(.text(size - 2, isHead ? .semibold : .regular)).lineSpacing(2.5).foregroundStyle(isHead ? Color.of(.yellow) : .ink)
				.fixedSize(horizontal: false, vertical: true)
				.lineLimit(isOneLine ? 1 : nil)
				.multilineTextAlignment(isRight ? .trailing : .leading)
		}

		private func scroll(_ widths: [CGFloat]) -> some View {
			HStack(alignment: .top, spacing: 0) {
				VStack(alignment: .leading, spacing: 0) {
					ForEach(Array(rows.enumerated()), id: \.offset) { index, row in line(row, index: index, columns: [0], widths: widths, isOneLine: true) }
				}
				.overlay(alignment: .trailing) { Rectangle().fill(Color.hair).frame(width: 1) }
				ScrollView(.horizontal) {
					VStack(alignment: .leading, spacing: 0) {
						ForEach(Array(rows.enumerated()), id: \.offset) { index, row in line(row, index: index, columns: Array(widths.indices.dropFirst()), widths: widths, isOneLine: true) }
					}
				}
				.scrollIndicators(.hidden)
				.fadesAtSide()
			}
		}

		// MARK: List

		private func entry(_ name: String, _ value: String) -> some View {
			Text("\(words(name, codeSize: size - 4, size: size - 3.5, color: .of(.yellow)).font(.text(size - 3.5, .semibold)).foregroundStyle(Color.of(.yellow)))  \(words(value, codeSize: size - 3.5, size: size - 2))")
				.font(.text(size - 2)).lineSpacing(3).foregroundStyle(Color.ink)
		}

		private var entries: some View {
			VStack(alignment: .leading, spacing: 0) {
				ForEach(Array(rows.dropFirst().enumerated()), id: \.offset) { index, row in
					VStack(alignment: .leading, spacing: 5) {
						if let first = row.first, !first.isEmpty { words(first, codeSize: size - 2.5, size: size - 1).font(.text(size - 1, .bold)).foregroundStyle(Color.ink) }
						ForEach(Array(row.enumerated().dropFirst()), id: \.offset) { column, value in
							if !value.isEmpty { entry(column < rows[0].count ? rows[0][column] : "", value) }
						}
					}
					.frame(maxWidth: .infinity, alignment: .leading)
					.padding(.horizontal, 13)
					.padding(.vertical, 11)
					.overlay(alignment: .top) { if index > 0 { Rectangle().fill(Color.hair).frame(height: 0.7) } }
				}
			}
		}
	#endif
}

extension View {
	/// What goes on beyond either edge fades out there, until it is scrolled into sight.
	func fadesAtSide() -> some View { modifier(SideFade()) }
}

private struct SideFade: ViewModifier {
	@State private var hidden = Sides()

	/// The sides where more is out of sight.
	private struct Sides: Equatable {
		var leading = false
		var trailing = false
	}

	func body(content: Content) -> some View {
		content
			.onScrollGeometryChange(for: Sides.self) { @Sendable in
				Sides(leading: $0.contentOffset.x > 2, trailing: $0.contentOffset.x + $0.containerSize.width < $0.contentSize.width - 2)
			} action: { hidden = $1 }
			.mask {
				HStack(spacing: 0) {
					LinearGradient(colors: [.black.opacity(hidden.leading ? 0 : 1), .black], startPoint: .leading, endPoint: .trailing).frame(width: 26)
					Rectangle()
					LinearGradient(colors: [.black, .black.opacity(hidden.trailing ? 0 : 1)], startPoint: .leading, endPoint: .trailing).frame(width: 26)
				}
			}
	}
}
