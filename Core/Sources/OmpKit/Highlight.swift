import Foundation

/// Colors for code, commands and their output, found in one pass without knowing the whole grammar of a language.
public enum Ink: Hashable, Sendable {
	case keyword, string, number, type, function, property, comment, punctuation
	/// Of a shell: the program, an option, a variable.
	case command, flag, variable
	/// Of an output: a path, and words that say how it went.
	case path, good, bad, warning, faint
}

public struct Span: Hashable, Sendable {
	public var range: Range<String.Index>
	public var ink: Ink
}

public enum Language: Hashable, Sendable {
	case shell, script, python, c, data, markup, prose

	/// By the name in a code block, or the end of a file's name.
	public init(_ name: String) {
		let name = name.lowercased()
		self =
			switch name.split(separator: ".").last.map(String.init) ?? name {
			case "sh", "bash", "zsh", "shell", "console", "fish": .shell
			case "py", "python", "pyi", "ipynb", "rb", "ruby": .python
			case "json", "jsonl", "yaml", "yml", "toml", "ini", "conf", "env", "service": .data
			case "html", "xml", "svg", "vue", "plist": .markup
			case "md", "markdown", "txt", "text", "log", "": .prose
			case "c", "h", "cpp", "cc", "hpp", "cu", "rs", "rust", "go", "java", "kt", "swift", "cs", "zig", "metal": .c
			default: .script
			}
	}
}

extension String {
	/// Where which color goes when this is code.
	public func spans(as language: Language) -> [Span] {
		var lexer = Lexer(self, language)
		return switch language {
		case .prose: []
		case .shell: lexer.shell()
		default: lexer.code()
		}
	}

	/// Where which color goes when this is what a command put out.
	public var outputSpans: [Span] {
		if contains("\n@@ ") || hasPrefix("diff --git") { return diffSpans }
		var lexer = Lexer(self, .prose)
		return lexer.output()
	}

	private var diffSpans: [Span] {
		var spans: [Span] = []
		enumerateSubstrings(in: startIndex..., options: .byLines) { line, range, _, _ in
			guard let line else { return }
			let ink: Ink? = line.hasPrefix("@@") || line.hasPrefix("diff ") || line.hasPrefix("+++") || line.hasPrefix("---") ? .path : line.hasPrefix("+") ? .good : line.hasPrefix("-") ? .bad : nil
			if let ink { spans.append(Span(range: range, ink: ink)) }
		}
		return spans
	}
}

private struct Lexer {
	private let text: String
	private let language: Language
	private var at: String.Index
	private var spans: [Span] = []

	init(_ text: String, _ language: Language) {
		self.text = text
		self.language = language
		at = text.startIndex
	}

	private var isDone: Bool { at == text.endIndex }
	private var now: Character { text[at] }
	private func peek(_ offset: Int = 1) -> Character? { text.index(at, offsetBy: offset, limitedBy: text.endIndex).flatMap { $0 < text.endIndex ? text[$0] : nil } }
	private func starts(_ prefix: String) -> Bool { text[at...].hasPrefix(prefix) }
	private mutating func step(_ count: Int = 1) { at = text.index(at, offsetBy: count, limitedBy: text.endIndex) ?? text.endIndex }
	private mutating func skip(while test: (Character) -> Bool) { while !isDone, test(now) { step() } }
	private mutating func paint(_ ink: Ink, _ body: (inout Self) -> Void) {
		let start = at
		body(&self)
		if at > start { spans.append(Span(range: start..<at, ink: ink)) }
	}

	private mutating func string(_ quote: Character, spansLines: Bool) {
		paint(.string) { lexer in
			let isTriple = lexer.starts(String(repeating: quote, count: 3))
			lexer.step(isTriple ? 3 : 1)
			while !lexer.isDone {
				if lexer.now == "\\" { lexer.step(2); continue }
				if lexer.now == "\n", !spansLines, !isTriple { return }
				if isTriple ? lexer.starts(String(repeating: quote, count: 3)) : lexer.now == quote { return lexer.step(isTriple ? 3 : 1) }
				lexer.step()
			}
		}
	}

	private static let keywords: Set<Substring> = Set(
		"""
		abstract actor any as assert async await break case catch class const continue crate def default defer del do elif else enum except export extends \
		extension extern final finally fn for from func function global go guard if impl implements import in inline init inout interface internal is lambda let \
		loop match mod module move mut namespace new nonisolated not of operator or and override package pass private protocol pub public raise readonly ref \
		return satisfies self sizeof some static struct super switch template then this throw throws trait try type typealias typedef typeof union unless unsafe \
		until use using var virtual void where while with yield chan select range map end begin elsif echo print
		""".split(separator: " "))
	private static let constants: Set<Substring> = ["true", "false", "nil", "null", "None", "True", "False", "undefined", "NaN"]

	private static func isWord(_ character: Character) -> Bool { character.isLetter || character.isNumber || character == "_" }

	mutating func code() -> [Span] {
		while !isDone {
			let character = now
			if character.isWhitespace { step(); continue }
			let hashes = language == .python || language == .data
			if starts("//") && !hashes || character == "#" && hashes || starts("--") && language == .data {
				paint(.comment) { $0.skip { $0 != "\n" } }
			} else if starts("/*") {
				paint(.comment) { lexer in
					while !lexer.isDone, !lexer.starts("*/") { lexer.step() }
					lexer.step(2)
				}
			} else if character == "\"" || character == "`" {
				string(character, spansLines: character == "`")
				keyBefore()
			} else if character == "'" {
				// Not a Rust lifetime.
				if language == .c, let next = peek(2), next != "'", peek() != "\\" { step() } else { string("'", spansLines: false) }
			} else if character.isNumber {
				paint(.number) { $0.skip { Self.isWord($0) || $0 == "." } }
			} else if character == "@" || character == "#" {
				paint(.keyword) { lexer in
					lexer.step()
					lexer.skip(while: Self.isWord)
				}
			} else if character == "<", language == .markup {
				paint(.keyword) { lexer in lexer.skip { !$0.isWhitespace && $0 != ">" } }
			} else if character.isLetter || character == "_" || character == "$" {
				let start = at
				step()
				skip(while: Self.isWord)
				word(start..<at)
			} else {
				paint(.punctuation) { lexer in lexer.skip { !Self.isWord($0) && !$0.isWhitespace && !"\"'`@#$/<".contains($0) } }
				if at < text.endIndex, now == character { step() }
			}
		}
		return spans
	}

	private mutating func word(_ range: Range<String.Index>) {
		let word = text[range]
		let isMember = range.lowerBound > text.startIndex && text[text.index(before: range.lowerBound)] == "."
		let ink: Ink? =
			if Self.constants.contains(word) { .number } else if !isMember, Self.keywords.contains(word) { .keyword } else if !isDone, now == "(" { .function } else if word.first?.isUppercase == true {
				.type
			} else if !isDone, now == ":", language == .data { .property } else if isMember { .property } else { nil }
		if let ink { spans.append(Span(range: range, ink: ink)) }
	}

	/// A string that names a field, as in JSON.
	private mutating func keyBefore() {
		if language == .data || language == .script, !isDone, now == ":", let last = spans.indices.last { spans[last].ink = .property }
	}

	mutating func shell() -> [Span] {
		/// The next word is a program.
		var isStart = true
		while !isDone {
			let character = now
			if character == "\n" { isStart = true; step() } else if character.isWhitespace { step() } else if character == "\\" { step(2) } else if character == "#", at == text.startIndex || text[text.index(before: at)].isWhitespace {
				paint(.comment) { $0.skip { $0 != "\n" } }
			} else if character == "'" || character == "\"" {
				string(character, spansLines: true)
				isStart = false
			} else if character == "$" {
				if peek() == "(" { paint(.punctuation) { $0.step(2) }; isStart = true } else {
					paint(.variable) { lexer in
						lexer.step()
						if !lexer.isDone, lexer.now == "{" { lexer.skip { $0 != "}" }; lexer.step() } else { lexer.skip(while: Self.isWord) }
					}
				}
			} else if "|&;(){}<>".contains(character) {
				paint(.punctuation) { $0.skip { "|&;(){}<>".contains($0) } }
				if character != "<", character != ">" { isStart = true }
			} else {
				let start = at
				skip { !$0.isWhitespace && !"|&;(){}<>'\"$\\".contains($0) }
				if at == start { step(); continue }
				let word = text[start..<at]
				let ink: Ink?
				if isStart, let equals = word.firstIndex(of: "="), equals > word.startIndex {
					spans.append(Span(range: start..<equals, ink: .variable))
					continue
				}
				if ["do", "then", "else", "if", "while", "for", "in", "done", "fi", "case", "esac", "until", "elif"].contains(word) {
					ink = .keyword
					isStart = !["for", "in", "done", "fi", "case", "esac"].contains(word)
				} else if isStart {
					ink = .command
					isStart = ["sudo", "time", "exec", "nohup", "env", "timeout", "xargs", "nice"].contains(word)
				} else {
					ink = word.hasPrefix("-") ? .flag : word.contains("/") ? .path : word.allSatisfy(\.isNumber) ? .number : nil
				}
				if let ink { spans.append(Span(range: start..<at, ink: ink)) }
			}
		}
		return spans
	}

	private static let good: Set<String> = ["ok", "pass", "passed", "passes", "success", "successful", "succeeded", "done", "ready", "active", "green", "completed", "installed", "built", "up"]
	private static let bad: Set<String> = ["error", "errors", "fail", "failed", "fails", "failure", "failures", "fatal", "panic", "exception", "denied", "refused", "killed", "traceback", "invalid", "missing", "crashed"]
	private static let warning: Set<String> = ["warn", "warning", "warnings", "deprecated", "skipped", "timeout", "retry", "retrying", "pending"]

	mutating func output() -> [Span] {
		while !isDone {
			let character = now
			if "✓✔✅●".contains(character) { paint(.good) { $0.step() } } else if "✗✘❌✖".contains(character) { paint(.bad) { $0.step() } } else if character == "\"" {
				string("\"", spansLines: false)
				if !isDone, now == ":", let last = spans.indices.last { spans[last].ink = .property }
			} else if Self.isWord(character) || character == "/" || character == "~" {
				let start = at
				skip { Self.isWord($0) || "/.-_~@+%:".contains($0) }
				let word = text[start..<at]
				let plain = word.trimmingCharacters(in: CharacterSet(charactersIn: ":.-")).lowercased()
				let ink: Ink? =
					if Self.good.contains(plain) { .good } else if Self.bad.contains(plain) { .bad } else if Self.warning.contains(plain) { .warning } else if word.contains("/"), word.count > 2 { .path } else if character.isNumber {
						.number
					} else if word.hasSuffix(":"), word.count > 2 { .property } else if word.dropFirst().contains("."), word.last?.isLetter == true, word.first?.isLetter == true { .path } else { nil }
				if let ink { spans.append(Span(range: start..<at, ink: ink)) }
			} else if "│├└─┌┐┘┤┬┴┼|=".contains(character) { paint(.faint) { $0.step() } } else { step() }
		}
		return spans
	}
}
