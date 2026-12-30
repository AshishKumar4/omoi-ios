import Foundation

/// A comment on a text: on a part of it, or on all of it.
public struct Note: Identifiable, Hashable, Sendable {
	public let id: UUID
	/// Where the part is in the text as it is shown; nil stands for all of it.
	public let range: NSRange?
	public let quote: String?
	public var text: String
	/// Whose text it is, where comments on several texts go out together.
	public let source: String?

	public init(on range: NSRange?, of shown: String, text: String) {
		id = UUID()
		self.text = text
		source = nil
		let part = range.flatMap { $0.length > 0 ? Range($0, in: shown) : nil }
		self.range = part == nil ? nil : range
		// The spaces before a line of code belong to it.
		quote = part.map { shown[$0].trimmingCharacters(in: .newlines) }
	}

	/// A comment on words as they were selected, in the text `source` names; nil for all of it.
	public init(quote: String?, text: String, source: String?) {
		(id, range, self.quote, self.text, self.source) = (UUID(), nil, quote, text, source)
	}

	/// The same note on a text that may have grown since. A part that is not there any more keeps its words, not its place.
	public func anchored(in shown: String) -> Note {
		guard let range, let quote else { return self }
		if let part = Range(range, in: shown), shown[part].trimmingCharacters(in: .newlines) == quote { return self }
		return Note(id: id, range: shown.range(of: quote).map { NSRange($0, in: shown) }, quote: quote, text: text, source: source)
	}

	private init(id: UUID, range: NSRange?, quote: String?, text: String, source: String?) {
		(self.id, self.range, self.quote, self.text, self.source) = (id, range, quote, text, source)
	}
}

extension [Note] {
	/// All of them as one message, set as OMP sets the comments of its own `/annotate`.
	public func feedback(on source: String) -> String {
		let parts = enumerated().map { index, note in note.part(index + 1, of: nil) }
		return (["# Feedback on \(source)"] + parts).joined(separator: "\n\n")
	}

	/// Comments that may be on several texts: on one, as `feedback(on:)`; on more, each says which it is on.
	public var feedback: String {
		let sources = Set(compactMap(\.source))
		guard sources.count > 1 else { return feedback(on: sources.first ?? "your reply") }
		return (["# Feedback"] + enumerated().map { index, note in note.part(index + 1, of: note.source) }).joined(separator: "\n\n")
	}
}

extension Note {
	/// One comment of a message of comments, with the words it is on.
	fileprivate func part(_ number: Int, of source: String?) -> String {
		guard let quote else { return "## \(number). \(source.map { "Feedback on all of \($0)" } ?? "General feedback")\n\n\(text)" }
		let isInline = !quote.contains { $0.isNewline || $0 == "`" }
		return "## \(number). Feedback on this part\(source.map { " of \($0)" } ?? ""):\n\n\(isInline ? "\"\(quote)\"" : quote.fenced)\n\n\(text)"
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
