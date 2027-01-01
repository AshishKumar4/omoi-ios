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
			if let overall = feedback.overall {
				Rectangle().fill(Color.accent.opacity(0.3)).frame(height: 0.7)
				PromptText(text: overall, clicked: clicked, isPlain: isPlain).environment(\.row, "\(row ?? "") overall")
			}
		}
	}
}

/// The words a comment is on, quiet beside a bar: their start, until they are opened.
private struct QuotedWords: View {
	let quote: [FeedbackQuote]
	@State private var isOpen = false
	@Environment(\.reveal) private var reveal

	var body: some View {
		let start = quoteStart(quote: quote, lines: 6)
		VStack(alignment: .leading, spacing: 7) {
			ForEach(Array((isOpen ? quote : start ?? quote).enumerated()), id: \.offset) { _, part in
				switch part {
				case .words(let words): Text(words).lineSpacing(2.5)
				case .table(let rows): cells(rows)
				}
			}
			if start != nil { Button(isOpen ? "Show less" : "Show all") { reveal { isOpen.toggle() } }.font(.text(12.5, .semibold)).foregroundStyle(Color.accent).buttonStyle(.plain) }
		}
		.font(.text(14))
		.foregroundStyle(Color.quiet)
		.padding(.leading, 12)
		.overlay(alignment: .leading) { Capsule().fill(Color.accent.opacity(0.55)).frame(width: 2.5) }
	}

	private func cells(_ rows: [[String]]) -> some View {
		Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 6) {
			ForEach(Array(rows.enumerated()), id: \.offset) { line, cells in
				// A first line with no name of its own holds the names of the columns.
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
