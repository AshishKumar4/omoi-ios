import OmpKit
import SwiftUI

/// A message of comments as what it says: each comment in the user's words, below the words it is on.
struct FeedbackView: View {
	let feedback: Feedback
	var clicked: (@MainActor () -> Void)?
	var isPlain = false
	@Environment(\.row) private var row

	/// Comments on the agent's last answer need not say so.
	private func named(_ source: String?) -> String? { source == "your reply" ? nil : source }

	var body: some View {
		let count = feedback.comments.count
		VStack(alignment: .leading, spacing: 16) {
			HStack(alignment: .firstTextBaseline, spacing: 6) {
				Image(systemName: count == 1 ? "text.bubble.fill" : "bubble.left.and.text.bubble.right.fill").font(.system(size: 11, weight: .semibold))
				Text((count == 1 ? "Comment" : "\(count) comments") + (named(feedback.source).map { " on \($0)" } ?? "")).font(.text(12.5, .semibold)).lineLimit(1)
			}
			.foregroundStyle(Color.accent)
			ForEach(Array(feedback.comments.enumerated()), id: \.offset) { index, comment in
				VStack(alignment: .leading, spacing: 9) {
					if let source = named(comment.source) { Text("On \(source)").font(.text(12.5, .medium)).foregroundStyle(Color.quiet).lineLimit(1) }
					if !comment.quote.isEmpty { QuotedWords(quote: comment.quote) }
					// Its texts are its own in the row: each comment begins with a first block.
					PromptText(text: comment.text, clicked: clicked, isPlain: isPlain).environment(\.row, "\(row ?? "") \(index)")
				}
			}
		}
	}
}

/// The words a comment is on, quiet beside a bar: their start, until they are opened.
private struct QuotedWords: View {
	let quote: [FeedbackQuote]
	@State private var isOpen = false
	@Environment(\.reveal) private var reveal

	private static let most = 4

	/// As many lines as show of each part, as far as the room for a start goes; none for all of them.
	private var parts: [(part: FeedbackQuote, lines: Int?)] {
		guard !isOpen else { return quote.map { ($0, nil) } }
		var room = Self.most
		return quote.compactMap { part in
			guard room > 0 else { return nil }
			defer { room -= Self.lines(of: part) }
			return (part, room)
		}
	}

	private static func lines(of part: FeedbackQuote) -> Int {
		switch part {
		case .words(let words): words.tight.split(separator: "\n", omittingEmptySubsequences: false).reduce(0) { $0 + 1 + $1.count / 72 }
		case .table(let rows): rows.count
		}
	}

	var body: some View {
		let isLong = quote.reduce(0) { $0 + Self.lines(of: $1) } > Self.most
		VStack(alignment: .leading, spacing: 7) {
			ForEach(Array(parts.enumerated()), id: \.offset) { _, shown in
				switch shown.part {
				case .words(let words): Text(words.tight).lineSpacing(2.5).lineLimit(shown.lines)
				case .table(let rows): cells(shown.lines.map { Array(rows.prefix($0)) } ?? rows)
				}
			}
			if isLong { Button(isOpen ? "Show less" : "Show all") { reveal { isOpen.toggle() } }.font(.text(12.5, .semibold)).foregroundStyle(Color.accent).buttonStyle(.plain) }
		}
		.font(.text(14))
		.foregroundStyle(Color.quiet)
		.padding(.leading, 12)
		.overlay(alignment: .leading) { Capsule().fill(Color.accent.opacity(0.55)).frame(width: 2.5) }
		.contentShape(.rect)
		.onTapGesture { if isLong { reveal { isOpen.toggle() } } }
	}

	private func cells(_ rows: [[String]]) -> some View {
		Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 6) {
			ForEach(Array(rows.enumerated()), id: \.offset) { line, cells in
				// A line above them all with no name of its own holds the names of the columns.
				let isHead = line == 0 && cells[0].isEmpty
				if line > 0 { Rectangle().fill(Color.hair).frame(height: 0.7).gridCellUnsizedAxes(.horizontal) }
				GridRow {
					ForEach(Array(cells.enumerated()), id: \.offset) { column, cell in
						Text(cell).font(.text(13, isHead || column == 0 ? .semibold : .regular)).lineLimit(isOpen ? nil : 2)
					}
				}
			}
		}
	}
}
