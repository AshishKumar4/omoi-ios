import Foundation
import OmoiCore

// Reading is the shared core's: turns, the rows of the list with their steps, Markdown blocks and the colors of code.
// The names here are those the views have always read.

public typealias Turn = ReadTurn
public typealias Step = ReadStep
public typealias Row = ReadRow
public typealias MarkdownBlock = TextBlock
public typealias Language = CodeLanguage
public typealias Ink = CodeInk

extension ReadTurn: Identifiable {
	public typealias Work = TurnWork
	public typealias Event = TurnEvent
	public typealias Prompt = TurnPrompt
}

extension TurnWork: Identifiable {
	public var id: String {
		switch self {
		case .thought(let id, _, _), .said(let id, _): id
		case .step(let step): step.id
		case .event(let event): event.id
		case .kept(let from, _): from
		}
	}
}

extension TurnEvent: Identifiable {
	public typealias Kind = TurnEventKind
}

extension ReadStep: Identifiable {
	public typealias Kind = StepKind

	/// The same step, whole: as its call is written in `called`, ended by `ended`, the entry with its whole result; none
	/// where `called` has no such call.
	public func whole(called: Entry, ended: Entry) -> Step? { wholeStep(shown: self, called: called, ended: ended) }
}

extension StepKind {
	/// What a tool's name says a step does.
	public init(tool: String) { self = stepKind(tool: tool) }
}

extension ReadRow: Identifiable {
	/// The rows of entries the app read itself, such as an agent's transcript: while it works, all it says shows.
	public static func rows(of entries: [Entry], isWorking: Bool) -> [Row] { readEntries(entries: entries, isWorking: isWorking) }

	public var id: String {
		switch self {
		case .prompt(let id, _), .thoughts(let id, _, _), .text(let id, _), .work(let id, _, _): id
		}
	}

	/// The steps of a phase; others have none.
	public var steps: [Step] {
		guard case .work(_, let items, _) = self else { return [] }
		return items.compactMap { if case .step(let step) = $0 { step } else { nil } }
	}

	/// What a phase changed in files, in order; of the steps the PC keeps back, how much alone.
	public var changes: [FileEdit] {
		guard case .work(_, let items, _) = self else { return [] }
		return items.flatMap { item -> [FileEdit] in
			switch item {
			case .step(let step): step.facts.changes ?? []
			case .kept(_, let tally): tally.changes.map { FileEdit(path: $0.path, diff: "", added: $0.added, removed: $0.removed) }
			case .thought, .said, .event: []
			}
		}
	}
}

extension TextBlock {
	/// The blocks of a model's Markdown, also while it is still being written.
	public static func blocks(of text: String) -> [TextBlock] { textBlocks(text: text) }
}

extension CodeLanguage {
	/// By the name in a code block, or the end of a file's name.
	public init(_ name: String) { self = codeLanguage(name: name) }
}

/// Where a color goes in a text.
public struct Span: Hashable, Sendable {
	public var range: Range<String.Index>
	public var ink: Ink
}

extension String {
	/// Where which color goes when this is code.
	public func spans(as language: Language) -> [Span] { spans(codeSpansAs(code: self, language: language)) }

	/// Where which color goes when this is what a command put out.
	public var outputSpans: [Span] { spans(OmoiCore.outputSpans(text: self)) }

	/// The core's spans, in bytes, as places in this text.
	private func spans(_ spans: [CodeSpan]) -> [Span] {
		spans.map { span in
			let (start, end) = (utf8.index(utf8.startIndex, offsetBy: Int(span.start)), utf8.index(utf8.startIndex, offsetBy: Int(span.end)))
			return Span(range: start..<end, ink: span.ink)
		}
	}
}
