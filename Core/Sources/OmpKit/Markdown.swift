import Foundation

/// The blocks of a model's Markdown. Inline styles are left to `AttributedString`.
public enum MarkdownBlock: Hashable, Sendable {
	case paragraph(String)
	case heading(Int, String)
	/// In a list, as deep as the item it belongs to.
	case code(language: String, String, isNested: Bool)
	case item(depth: Int, marker: String, String)
	case quote(String)
	/// The first row is the head; `trailing` are the columns set to the right.
	case table([[String]], trailing: Set<Int>)
	case rule

	public static func blocks(of text: String) -> [MarkdownBlock] {
		var blocks: [MarkdownBlock] = []
		var paragraph: [Substring] = []
		func flush() {
			if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
			paragraph = []
		}
		/// Where the items of each depth of the running list start.
		var indents: [Int] = []
		var lines = text.withoutTags.split(separator: "\n", omittingEmptySubsequences: false)[...]
		while let line = lines.popFirst() {
			let trimmed = line.drop { $0 == " " || $0 == "\t" }
			let indent = line.count - trimmed.count
			if let fence = ["```", "~~~"].first(where: trimmed.hasPrefix) {
				flush()
				var code: [Substring] = []
				// A reply being written has no closing fence yet.
				while let next = lines.popFirst(), !next.drop(while: { $0 == " " }).hasPrefix(fence) {
					code.append(next.dropFirst(min(indent, next.prefix { $0 == " " }.count)))
				}
				let language = trimmed.drop { $0 == "`" || $0 == "~" }.trimmingCharacters(in: .whitespaces)
				blocks.append(.code(language: language, code.joined(separator: "\n"), isNested: indent > 0 && !indents.isEmpty))
			} else if trimmed.isEmpty {
				flush()
			} else if trimmed.hasPrefix("#"), case let level = trimmed.prefix(while: { $0 == "#" }).count, level <= 6,
				trimmed.dropFirst(level).hasPrefix(" ")
			{
				flush()
				blocks.append(.heading(level, String(trimmed.dropFirst(level + 1))))
			} else if ["---", "***", "___"].contains(trimmed.trimmingCharacters(in: .whitespaces)) {
				flush()
				blocks.append(.rule)
			} else if trimmed.hasPrefix(">") {
				flush()
				let line = String(trimmed.dropFirst().drop { $0 == " " })
				// `> [!NOTE]` names the kind of the quote.
				if line.hasPrefix("[!"), line.hasSuffix("]") { blocks.append(.quote("**\(line.dropFirst(2).dropLast().capitalized)**")) } else if case .quote(let before)? = blocks.last {
					blocks[blocks.count - 1] = .quote("\(before)\n\(line)")
				} else { blocks.append(.quote(line)) }
			} else if trimmed.hasPrefix("|"), let next = lines.first, isDivider(next) {
				flush()
				var rows = [cells(trimmed)]
				let trailing = Set(cells(next).enumerated().filter { $0.element.hasSuffix(":") && !$0.element.hasPrefix(":") }.map(\.offset))
				lines.removeFirst()
				while let row = lines.first, row.drop(while: { $0 == " " }).hasPrefix("|") {
					rows.append(cells(row))
					lines.removeFirst()
				}
				blocks.append(.table(rows, trailing: trailing))
			} else if let (marker, rest) = listItem(trimmed) {
				flush()
				if case .item? = blocks.last {} else if case .code(_, _, true)? = blocks.last {} else if indent == 0 { indents = [] }
				// Two, three or four spaces: what counts is which item it stands under.
				while let last = indents.last, last > indent { indents.removeLast() }
				if indents.last != indent { indents.append(indent) }
				blocks.append(.item(depth: indents.count - 1, marker: marker, rest))
			} else if indent > 0, paragraph.isEmpty, case .item(let depth, let marker, let text)? = blocks.last {
				blocks[blocks.count - 1] = .item(depth: depth, marker: marker, "\(text)\n\(trimmed)")
			} else {
				paragraph.append(trimmed)
			}
		}
		flush()
		return blocks
	}

	private static func listItem(_ line: Substring) -> (String, String)? {
		if let bullet = line.first, "-*+".contains(bullet), line.dropFirst().hasPrefix(" ") {
			return ("•", String(line.dropFirst(2)))
		}
		let number = line.prefix { $0.isASCII && $0.isNumber }
		guard !number.isEmpty, number.count < 5, line.dropFirst(number.count).hasPrefix(". ") else { return nil }
		return ("\(number).", String(line.dropFirst(number.count + 2)))
	}

	private static func isDivider(_ line: Substring) -> Bool {
		line.contains("-") && line.contains("|") && line.allSatisfy { "|-: \t".contains($0) }
	}

	private static func cells(_ line: Substring) -> [String] {
		var row = line.trimmingCharacters(in: .whitespaces)[...]
		if row.hasPrefix("|") { row.removeFirst() }
		if row.hasSuffix("|") { row.removeLast() }
		// `\|` is a bar in a cell, not its end.
		return row.replacing("\\|", with: "\u{1}").split(separator: "|", omittingEmptySubsequences: false).map {
			$0.replacing("\u{1}", with: "|").trimmingCharacters(in: .whitespaces)
		}
	}
}

extension String {
	/// Without the few HTML tags models write into Markdown; code keeps them.
	fileprivate var withoutTags: String {
		guard contains("<") else { return self }
		return split(separator: "`", omittingEmptySubsequences: false).enumerated().map { index, part in
			index.isMultiple(of: 2)
				? String(part).replacing(/<br\s*\/?>/.ignoresCase(), with: " \u{2028}").replacing(/<\/?(?:details|summary|sub|sup|kbd|div|span|p|center|u)\b[^>]*>/.ignoresCase(), with: "")
				: String(part)
		}
		.joined(separator: "`")
	}
}
