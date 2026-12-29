import Foundation

/// A comment on a text: on a part of it, or on all of it.
public struct Note: Identifiable, Hashable, Sendable {
	public let id: UUID
	/// Where the part is in the text as it is shown; nil stands for all of it.
	public let range: NSRange?
	public let quote: String?
	public var text: String

	public init(on range: NSRange?, of shown: String, text: String) {
		id = UUID()
		self.text = text
		let part = range.flatMap { $0.length > 0 ? Range($0, in: shown) : nil }
		self.range = part == nil ? nil : range
		quote = part.map { shown[$0].trimmingCharacters(in: .whitespacesAndNewlines) }
	}
}

extension [Note] {
	/// All of them as one message, set as OMP sets the comments of its own `/annotate`.
	public func feedback(on source: String) -> String {
		let parts = enumerated().map { index, note in
			guard let quote = note.quote else { return "## \(index + 1). General feedback\n\n\(note.text)" }
			let isInline = !quote.contains { $0.isNewline || $0 == "`" }
			return "## \(index + 1). Feedback on this part:\n\n\(isInline ? "\"\(quote)\"" : quote.fenced)\n\n\(note.text)"
		}
		return (["# Feedback on \(source)"] + parts).joined(separator: "\n\n")
	}
}

extension String {
	/// In a fence longer than any in it.
	fileprivate var fenced: String {
		let longest = matches(of: /`{3,}/).map(\.output.count).max() ?? 2
		let fence = String(repeating: "`", count: longest + 1)
		return "\(fence)text\n\(self)\n\(fence)"
	}
}
