import Foundation

/// A stretch of an agent's work, made up from a fixed seed: nothing of any session is in it, only the shape of one, as a
/// handful of rounded numbers. Most rounds are a short thought and one tool (read or bash) with its output; every
/// twelfth is a reply with headings, a list, and now and then a table and code; the last is a long report.
enum Stretch {
	/// The messages of the stretch, as entries, oldest first.
	static func messages(_ count: Int, seed: UInt64 = 29) -> [String] {
		var random = Seeded(seed)
		var lines: [String] = []
		var round = 0
		while lines.count < count {
			round += 1
			let isReply = round % 12 == 0 || lines.count >= count - 2
			let isReport = lines.count >= count - 2
			var content: [[String: Any]] = [["type": "thinking", "thinking": words(isReply ? 100...400 : 20...160, &random)]]
			if isReply {
				content.append(["type": "text", "text": reply(isReport ? 5000...6000 : 600...3000, table: round % 24 == 0 || isReport, code: round % 36 == 0 || isReport, &random)])
			}
			let tool = random.next() % 20 < 11 ? "read" : "bash"
			if !isReport {
				let arguments: [String: Any] = tool == "read" ? ["path": "src/\(word(&random))/\(word(&random)).swift"] : ["command": "\(word(&random)) \(words(10...40, &random))"]
				content.append(["type": "toolCall", "id": "call\(round)", "name": tool, "arguments": arguments])
			}
			lines.append(entry("g\(round)", ["role": "assistant", "content": content]))
			if !isReport {
				lines.append(entry("g\(round)r", ["role": "toolResult", "toolCallId": "call\(round)", "toolName": tool, "content": [["type": "text", "text": output(1000...6000, &random)]]]))
			}
		}
		return Array(lines.prefix(count))
	}

	private static func entry(_ id: String, _ message: [String: Any]) -> String {
		let object: [String: Any] = ["type": "message", "id": id, "timestamp": "2026-12-29T10:00:00Z", "message": message]
		guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return "{}" }
		return String(decoding: data, as: UTF8.self)
	}

	private static let syllables = ["ka", "ro", "mi", "te", "su", "na", "lo", "vi", "de", "pa", "ri", "go", "fe", "nu", "sha", "tor", "len", "bin"]

	private static func word(_ random: inout Seeded) -> String {
		(0..<(1 + Int(random.next() % 3))).map { _ in syllables[Int(random.next() % UInt64(syllables.count))] }.joined()
	}

	private static func words(_ length: ClosedRange<Int>, _ random: inout Seeded) -> String {
		let target = length.lowerBound + Int(random.next() % UInt64(length.count))
		var text = ""
		while text.count < target {
			text += (text.isEmpty ? "" : random.next() % 9 == 0 ? ". " : " ") + word(&random)
		}
		return text
	}

	/// A reply as an agent writes one: a heading, paragraphs, a list, and a table and code where asked for.
	private static func reply(_ length: ClosedRange<Int>, table: Bool, code: Bool, _ random: inout Seeded) -> String {
		let target = length.lowerBound + Int(random.next() % UInt64(length.count))
		var parts: [String] = []
		while parts.joined(separator: "\n\n").count < target {
			switch parts.count % 5 {
			case 0: parts.append("## " + words(12...30, &random).capitalized)
			case 1, 3: parts.append(words(200...600, &random) + ".")
			case 2: parts.append((0..<(3 + Int(random.next() % 4))).map { _ in "- " + words(30...90, &random) }.joined(separator: "\n"))
			default:
				if table {
					let rows = (0..<(3 + Int(random.next() % 4))).map { _ in "| \(word(&random)) | \(Int(random.next() % 900)) ms | \(words(10...30, &random)) |" }
					parts.append((["| part | time | what |", "|---|---|---|"] + rows).joined(separator: "\n"))
				} else if code {
					parts.append("```swift\n" + (0..<(6 + Int(random.next() % 15))).map { _ in "\tlet \(word(&random)) = \(word(&random))(\(word(&random)))" }.joined(separator: "\n") + "\n```")
				} else {
					parts.append(words(100...300, &random) + ".")
				}
			}
		}
		return parts.joined(separator: "\n\n")
	}

	/// What a tool gives: lines of 20 to 90 characters, as code and logs are.
	private static func output(_ length: ClosedRange<Int>, _ random: inout Seeded) -> String {
		let target = length.lowerBound + Int(random.next() % UInt64(length.count))
		var lines: [String] = []
		var size = 0
		while size < target {
			let line = String(repeating: "\t", count: Int(random.next() % 3)) + words(20...90, &random)
			lines.append(line)
			size += line.count + 1
		}
		return lines.joined(separator: "\n")
	}
}

/// SplitMix64: the same numbers from the same seed on every machine.
struct Seeded: RandomNumberGenerator {
	private var state: UInt64

	init(_ seed: UInt64) { state = seed }

	mutating func next() -> UInt64 {
		state &+= 0x9E37_79B9_7F4A_7C15
		var z = state
		z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
		z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
		return z ^ (z >> 31)
	}
}
