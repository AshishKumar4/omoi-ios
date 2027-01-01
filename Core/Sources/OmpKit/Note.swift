import Foundation
import OmoiCore

/// A comment on a text: on a part of it, or on all of it. Its rules are the shared core's (the words it is on, where they
/// are again, the message comments make); its places are those of AppKit's and UIKit's texts, in UTF-16 units.
public struct Note: Identifiable, Hashable, Sendable {
	public let id: UUID
	/// Where the part is in the text as it is shown; nil stands for all of it.
	public let range: NSRange?
	public let quote: String?
	public var text: String
	/// Whose text it is, where comments on several texts go out together.
	public let source: String?

	public init(on range: NSRange?, of shown: String, text: String) {
		let place = noteOn(shown: shown, range: range.map(NoteRange.init))
		(id, self.range, quote, self.text, source) = (UUID(), place.range.map(NSRange.init), place.quote, text, nil)
	}

	/// A comment on words as they were selected, in the text `source` names; nil for all of it.
	public init(quote: String?, text: String, source: String?) {
		(id, range, self.quote, self.text, self.source) = (UUID(), nil, quote, text, source)
	}

	/// The same note on a text that may have grown since. A part that is not there any more keeps its words, not its place.
	public func anchored(in shown: String) -> Note {
		guard let range, let quote else { return self }
		let now = noteAnchored(shown: shown, range: NoteRange(range), quote: quote).map(NSRange.init)
		return now == range ? self : Note(id: id, range: now, quote: quote, text: text, source: source)
	}

	/// The same comment, saying whose text it is on.
	public func on(_ source: String) -> Note { Note(id: id, range: range, quote: quote, text: text, source: source) }

	private init(id: UUID, range: NSRange?, quote: String?, text: String, source: String?) {
		(self.id, self.range, self.quote, self.text, self.source) = (id, range, quote, text, source)
	}

	fileprivate var said: NoteText { NoteText(quote: quote, text: text, source: source) }
}

extension [Note] {
	/// What goes out as the user sends `text` while these wait: one message of both. Nil where they do not go with it: there
	/// are none, or it is a command, which goes alone and leaves them for the next message.
	public func message(with text: String = "") -> String? { messageWithNotes(text: text, notes: map(\.said)) }
}

extension NoteRange {
	init(_ range: NSRange) { self.init(location: UInt64(range.location), length: UInt64(range.length)) }
}

extension NSRange {
	init(_ range: NoteRange) { self.init(location: Int(range.location), length: Int(range.length)) }
}
