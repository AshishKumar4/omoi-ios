import SwiftUI

/// A table on a phone. One that fits is a table, its columns as wide as their text asks. One of long texts in many
/// columns turns into a list with an entry for each row; one of many short values scrolls beside its first column.
struct TableView: View {
	let rows: [[String]]
	let trailing: Set<Int>
	let size: CGFloat
	/// Its place among the blocks of its text.
	var block = 0
	@State private var room = Self.usualRoom
	#if os(macOS)
		@Environment(\.row) private var row
	#endif
	@Environment(\.dynamicTypeSize) private var textSize

	private enum Shape { case grid([CGFloat]), entries, scroll([CGFloat]) }

	private static let side: CGFloat = 10
	/// The room it has before it is measured.
	private static var usualRoom: CGFloat {
		#if os(iOS)
			let screen = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen.bounds.width }.first ?? 402
			return screen - Stage.side * 2
		#else
			return 640
		#endif
	}

	private var columns: Int { rows.map(\.count).max() ?? 0 }

	var body: some View {
		Group {
			switch shape {
			case .grid(let widths): grid(widths)
			case .entries: entries
			case .scroll(let widths): scroll(widths)
			}
		}
		.surface(radius: 14)
		.frame(maxWidth: .infinity, alignment: .leading)
		.onGeometryChange(for: CGFloat.self, of: \.size.width) { if abs($0 - room) > 1 { room = $0 } }
	}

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
				let lines = String(MarkdownView.inline(cell).characters).split(whereSeparator: \.isNewline)
				whole[column] = max(whole[column], (lines.map(width).max() ?? 0) * stretch)
				let word = lines.flatMap { $0.split(whereSeparator: { " /_-.,".contains($0) }) }.map(width).max() ?? 0
				least[column] = max(least[column], min(word * stretch + 5, 130))
			}
		}
		return Widths(whole: whole, least: least)
	}

	private var shape: Shape {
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
				let isRight = trailing.contains(column)
				cell(column < row.count ? row[column] : "", isHead: index == 0, at: [index, column], isOneLine: isOneLine, isRight: isRight)
					.frame(width: widths[column], alignment: isRight ? .trailing : .leading)
					.padding(.horizontal, Self.side)
			}
		}
		.padding(.vertical, 8)
		.background(index == 0 ? Color.raised : .clear)
		.overlay(alignment: .top) { if index > 1 { Rectangle().fill(Color.hair).frame(height: 0.7) } }
	}

	@ViewBuilder private func cell(_ text: String, isHead: Bool, at place: [Int], isOneLine: Bool, isRight: Bool) -> some View {
		#if os(macOS)
			let letters = Lettering.letters(MarkdownView.inline(text, codeSize: size - 3.5), font: Lettering.text(size - 2, isHead ? .semibold : .regular), color: isHead ? .of(.yellow) : .ink, codeSize: size - 3.5)
			let _ = letters.addAttribute(.paragraphStyle, value: Lettering.paragraph(spacing: 2.5, breaks: isOneLine ? .byTruncatingTail : .byWordWrapping, alignment: isRight ? .right : .natural), range: NSRange(location: 0, length: letters.length))
			TextPiece(key: PieceKey(row: row ?? "", path: [block] + place), text: letters, source: "the table", wraps: !isOneLine)
		#else
			Text(MarkdownView.inline(text, codeSize: size - 3.5)).font(.text(size - 2, isHead ? .semibold : .regular)).lineSpacing(2.5).foregroundStyle(isHead ? Color.of(.yellow) : .ink)
				.fixedSize(horizontal: false, vertical: true)
				.lineLimit(isOneLine ? 1 : nil)
				.multilineTextAlignment(isRight ? .trailing : .leading)
		#endif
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

	@ViewBuilder private func title(_ text: String, at place: [Int]) -> some View {
		#if os(macOS)
			TextPiece(key: PieceKey(row: row ?? "", path: [block] + place), text: Lettering.letters(MarkdownView.inline(text, codeSize: size - 2.5), font: Lettering.text(size - 1, .bold), color: .ink, codeSize: size - 2.5), source: "the table")
		#else
			Text(MarkdownView.inline(text, codeSize: size - 2.5)).font(.text(size - 1, .bold)).foregroundStyle(Color.ink)
		#endif
	}

	@ViewBuilder private func entry(_ name: String, _ value: String, at place: [Int]) -> some View {
		#if os(macOS)
			let letters = Lettering.letters(MarkdownView.inline(name, codeSize: size - 4), font: Lettering.text(size - 3.5, .semibold), color: .of(.yellow), codeSize: size - 4)
			let _ = letters.append(NSAttributedString(string: "  "))
			let _ = letters.append(Lettering.letters(MarkdownView.inline(value, codeSize: size - 3.5), font: Lettering.text(size - 2), color: .ink, codeSize: size - 3.5))
			let _ = letters.addAttribute(.paragraphStyle, value: Lettering.paragraph(spacing: 3), range: NSRange(location: 0, length: letters.length))
			TextPiece(key: PieceKey(row: row ?? "", path: [block] + place), text: letters, source: "the table")
		#else
			Text("\(Text(MarkdownView.inline(name, codeSize: size - 4)).font(.text(size - 3.5, .semibold)).foregroundStyle(Color.of(.yellow)))  \(Text(MarkdownView.inline(value, codeSize: size - 3.5)))")
				.font(.text(size - 2)).lineSpacing(3).foregroundStyle(Color.ink)
		#endif
	}

	private var entries: some View {
		VStack(alignment: .leading, spacing: 0) {
			ForEach(Array(rows.dropFirst().enumerated()), id: \.offset) { index, row in
				VStack(alignment: .leading, spacing: 5) {
					if let first = row.first, !first.isEmpty { title(first, at: [index + 1, 0]) }
					ForEach(Array(row.enumerated().dropFirst()), id: \.offset) { column, value in
						if !value.isEmpty { entry(column < rows[0].count ? rows[0][column] : "", value, at: [index + 1, column]) }
					}
				}
				.frame(maxWidth: .infinity, alignment: .leading)
				.padding(.horizontal, 13)
				.padding(.vertical, 11)
				.overlay(alignment: .top) { if index > 0 { Rectangle().fill(Color.hair).frame(height: 0.7) } }
			}
		}
	}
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
