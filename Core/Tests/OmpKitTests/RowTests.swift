import Foundation
import Testing

@testable import OmpKit

private func entry(_ id: Int, _ role: String, _ content: String, more: String = "") -> String {
	#"{"type":"message","id":"\#(id)","timestamp":"2026-12-28T05:00:\#(id + 10).000Z","message":{"role":"\#(role)","content":[\#(content)]\#(more)}}"#
}
private func text(_ text: String) -> String { #"{"type":"text","text":"\#(text)"}"# }
private func thought(_ text: String) -> String { #"{"type":"thinking","thinking":"\#(text)"}"# }
private func call(_ id: String, _ name: String = "bash") -> String { #"{"type":"toolCall","id":"\#(id)","name":"\#(name)","arguments":{"command":"ls"}}"# }
private func result(_ entryId: Int, of id: String) -> String { entry(entryId, "toolResult", text("ok"), more: #","toolCallId":"\#(id)","toolName":"bash""#) }

private func rows(_ lines: [String], isWorking: Bool) throws -> [Row] {
	Row.rows(of: Turn.turns(of: try JSONDecoder().decode([Entry].self, from: Data("[\(lines.joined(separator: ","))]".utf8))), isWorking: isWorking)
}

/// Each row in a word: what is said, whole; a phase with the number of its steps, and of its thoughts and remarks.
private func words(_ rows: [Row]) -> [String] {
	rows.map { row in
		switch row {
		case .prompt(_, let prompt): "> \(prompt.text)"
		case .text(_, let text): text
		case .thoughts(_, let texts, let isNewest): "\(isNewest ? "thinks" : "thought") \(texts.count)"
		case .work(_, let items):
			"phase \(items.count { if case .step = $0 { true } else { false } })+\(items.count { if case .step = $0 { false } else { true } })"
		}
	}
}

private let turn = [
	entry(1, "user", text("Fix it")),
	entry(2, "assistant", [thought("Where?"), call("a")].joined(separator: ",")), result(3, of: "a"),
	entry(4, "assistant", [thought("There"), call("b"), call("c")].joined(separator: ",")), result(5, of: "b"), result(6, of: "c"),
	entry(7, "assistant", [text("Found it: the retry."), thought("Now the fix"), call("d")].joined(separator: ",")), result(8, of: "d"),
	entry(9, "assistant", text("Fixed.")),
]

@Test func whatWasSaidStaysAndTheWorkBetweenIsOnePhase() throws {
	#expect(words(try rows(turn, isWorking: false)) == ["> Fix it", "phase 3+2", "Found it: the retry.", "phase 1+1", "Fixed."])
}

@Test func aTurnReadsTheSameWhileItRunsAndAfterTheNextMessage() throws {
	let before = try rows(turn, isWorking: false)
	#expect(try rows(turn, isWorking: true).map(\.id) == before.map(\.id))
	let after = try rows(turn + [entry(10, "user", text("Thanks")), entry(11, "assistant", text("Any time."))], isWorking: true)
	#expect(Array(after.prefix(before.count)) == before)
	#expect(words(Array(after.dropFirst(before.count))) == ["> Thanks", "Any time."])
}

@Test func whatItThinksNowStandsBelowThePhase() throws {
	let sofar = Array(turn.prefix(3)) + [entry(4, "assistant", thought("There"))]
	#expect(words(try rows(sofar, isWorking: true)) == ["> Fix it", "phase 1+1", "thinks 1"])
	// The turn ended on it: nothing comes of it any more, and it belongs to the phase.
	#expect(words(try rows(sofar, isWorking: false)) == ["> Fix it", "phase 1+2"])
	#expect(words(try rows([turn[0], entry(2, "assistant", thought("Hm")), entry(3, "assistant", text("No."))], isWorking: false)) == ["> Fix it", "thought 1", "No."])
}

@Test func aLongTurnKeepsWhatItSaidAtLengthAndItsLastWords() throws {
	let long = Array(repeating: "A finding worth reading.", count: 20).joined(separator: " ")
	let said = ["Looking.", "The cause is the retry, which reuses no key.", "Now the test:", long, "Running it:", long + " And more.", "Fixed."]
	let lines = [entry(1, "user", text("Fix it"))] + said.enumerated().flatMap { index, words in
		[entry(2 + index * 2, "assistant", [text(words), call("c\(index)")].joined(separator: ",")), result(3 + index * 2, of: "c\(index)")]
	}
	// While it runs, all of it shows.
	#expect(try rows(lines, isWorking: true).count { if case .text = $0 { true } else { false } } == said.count)
	// Seven texts: the two longest, any other long one, and the last. The rest is in the phase it led to.
	let over = try rows(lines, isWorking: false)
	#expect(words(over) == ["> Fix it", "phase 3+3", long, "phase 2+1", long + " And more.", "phase 1+0", "Fixed.", "phase 1+0"])
	#expect(try Array(rows(lines + [entry(30, "user", text("Thanks"))], isWorking: true).prefix(over.count)) == over)
}
