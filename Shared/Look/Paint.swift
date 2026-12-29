import OmpKit
import SwiftUI

@MainActor extension Ink {
	var color: Color {
		switch self {
		case .keyword: .of(.keyword)
		case .string: .of(.string)
		case .number: .of(.number)
		case .type: .of(.type)
		case .function: .of(.function)
		case .property: .of(.variable)
		case .comment: .of(.comment)
		case .punctuation: .of(.punctuation)
		case .command: .of(.green)
		case .flag: .of(.yellow)
		case .variable: .of(.magenta)
		case .path: .of(.blue2)
		case .good: .good
		case .bad: .bad
		case .warning: .attention
		case .faint: .faint
		}
	}
}

@MainActor extension String {
	func painted(_ spans: [Span]) -> AttributedString {
		var styled = AttributedString(self)
		for span in spans {
			guard let start = AttributedString.Index(span.range.lowerBound, within: styled), let end = AttributedString.Index(span.range.upperBound, within: styled) else { continue }
			styled[start..<end].foregroundColor = span.ink.color
			if span.ink == .command || span.ink == .bad { styled[start..<end].inlinePresentationIntent = .stronglyEmphasized }
		}
		return styled
	}

	func painted(as language: Language) -> AttributedString { painted(spans(as: language)) }
	var paintedOutput: AttributedString { painted(outputSpans) }

	/// The first lines, up to about so many characters, cut between words.
	func start(of characters: Int, lines: Int) -> String {
		let head = split(separator: "\n", omittingEmptySubsequences: false).prefix(lines).joined(separator: "\n")
		guard head.count > characters else { return head.count < count ? head + "…" : head }
		let cut = head.prefix(characters)
		return String(cut[..<(cut.lastIndex(where: \.isWhitespace) ?? cut.endIndex)]) + "…"
	}

	func lastLines(_ count: Int) -> [String] {
		split(separator: "\n").lazy.filter { $0.contains { !$0.isWhitespace } }.suffix(count).map { String($0.prefix(220)) }
	}
}

/// Lines of an output, one row each, cut at the edge like in a narrow terminal.
struct OutputLines: View {
	let lines: [String]

	var body: some View {
		VStack(alignment: .leading, spacing: 2.5) {
			ForEach(Array(lines.enumerated()), id: \.offset) { _, line in Text(line.paintedOutput).lineLimit(1) }
		}
		.font(.mono(12))
		.foregroundStyle(Color.quiet)
		.frame(maxWidth: .infinity, alignment: .leading)
	}
}

/// A change, line by line, with the code in its own colors.
struct DiffView: View {
	let change: Facts.Change
	/// Lines to show; nil is all of them.
	var limit: Int?

	private struct Line: Identifiable {
		let id: Int
		var mark: Character
		var number: Substring
		var text: Substring
	}

	private static func lines(_ diff: String) -> [Line] {
		diff.split(separator: "\n", omittingEmptySubsequences: false).enumerated().map { index, line in
			// `+32|text`, or a plain diff without numbers.
			let mark = line.first.flatMap { "+- ".contains($0) ? $0 : nil } ?? " "
			let rest = line.dropFirst()
			let digits = rest.prefix { $0.isNumber }
			let hasNumber = !digits.isEmpty && rest.dropFirst(digits.count).first == "|"
			return Line(id: index, mark: line.isEmpty ? "~" : mark, number: hasNumber ? digits : "", text: hasNumber ? rest.dropFirst(digits.count + 1) : rest)
		}
	}

	var body: some View {
		let all = Self.lines(change.diff)
		// Starts just above the first change.
		let first = max(0, (all.firstIndex { $0.mark == "+" || $0.mark == "-" } ?? 0) - 1)
		let shown = limit.map { Array(all[first...].prefix($0)) } ?? all
		let language = Language(change.path ?? "")
		VStack(alignment: .leading, spacing: 0) {
			ForEach(shown) { line in
				let color: Color? = line.mark == "+" ? .of(.added) : line.mark == "-" ? .of(.removed) : nil
				HStack(alignment: .firstTextBaseline, spacing: 9) {
					Text(line.mark == "~" ? "⋯" : line.number).foregroundStyle(color?.opacity(0.85) ?? .faint).frame(minWidth: 27, alignment: .trailing)
					Text(String(line.text).painted(as: language)).foregroundStyle(color == nil ? Color.quiet : .ink).lineLimit(limit == nil ? nil : 1)
					Spacer(minLength: 0)
				}
				.padding(.trailing, 10)
				.padding(.vertical, 1.6)
				.background(color?.opacity(0.13) ?? .clear)
				.overlay(alignment: .leading) { if let color { Rectangle().fill(color).frame(width: 2.5) } }
			}
		}
		.font(.mono(12))
		.accessibilityElement(children: .combine)
	}
}
