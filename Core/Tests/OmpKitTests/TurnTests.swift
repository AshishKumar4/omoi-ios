import Foundation
import OmpRpc
import Testing

@testable import OmpKit

private func turns(_ lines: String) throws -> [Turn] { Turn.turns(of: try JSONDecoder().decode([Entry].self, from: Data("[\(lines)]".utf8))) }

@Test func aTurnKeepsAllOfItsWorkInOrder() throws {
	let turns = try turns(
		#"""
		{"type":"message","id":"1","timestamp":"2026-12-28T05:00:00.000Z","message":{"role":"user","content":[{"type":"text","text":"Fix it"},{"type":"image","mimeType":"image/png","data":"","elided":9}]}},
		{"type":"message","id":"2","timestamp":"2026-12-28T05:00:10.000Z","message":{"role":"assistant","cost":0.25,"content":[{"type":"thinking","thinking":"Let me look","elided":40},{"type":"text","text":"Looking."},{"type":"toolCall","id":"a","name":"read","arguments":{"path":"/x/a.ts"}},{"type":"toolCall","id":"b","name":"bash","arguments":{"command":"bun test\nmore","description":"Run the tests"}}]}},
		{"type":"message","id":"3","timestamp":"2026-12-28T05:00:12.000Z","message":{"role":"toolResult","toolCallId":"a","toolName":"read","content":[{"type":"text","text":"x"}],"isError":false}},
		{"type":"message","id":"4","timestamp":"2026-12-28T05:01:00.000Z","message":{"role":"toolResult","toolCallId":"b","toolName":"bash","content":[{"type":"text","text":"start","tail":"boom\n\n[took 40.0s]\n[exit code 1]","elided":900}],"isError":true,"details":{"ms":40000,"exitCode":1}}},
		{"type":"message","id":"5","timestamp":"2026-12-28T05:01:05.000Z","message":{"role":"assistant","cost":0.5,"content":[{"type":"toolCall","id":"c","name":"edit","arguments":{"path":"/x/a.ts"}},{"type":"toolCall","id":"d","name":"write","arguments":{"path":"/x/new.ts","content":"one\ntwo"}},{"type":"toolCall","id":"e","name":"write","arguments":{"to":"scout","message":"Go on"}}]}},
		{"type":"message","id":"6","timestamp":"2026-12-28T05:01:06.000Z","message":{"role":"toolResult","toolCallId":"c","toolName":"edit","content":[],"details":{"diff":"-1|a\n+1|b","added":1,"removed":1}}},
		{"type":"message","id":"7","timestamp":"2026-12-28T05:01:07.000Z","message":{"role":"toolResult","toolCallId":"d","toolName":"write","content":[{"type":"text","text":"ok"}]}},
		{"type":"custom_message","id":"8","timestamp":"2026-12-28T05:01:08.000Z","customType":"async-result","notice":{"jobs":[{"id":"t","type":"bash","status":"completed","ms":2000,"output":"200 pass"},{"id":"scout","type":"task","status":"completed","output":"# Found"}]}},
		{"type":"custom_message","id":"9","timestamp":"2026-12-28T05:01:09.000Z","customType":"irc:incoming","content":[{"type":"text","text":"<irc>x</irc>"}],"notice":{"from":"scout","message":"Found it"}},
		{"type":"message","id":"10","timestamp":"2026-12-28T05:01:12.000Z","message":{"role":"assistant","content":[{"type":"text","text":"Done."}]}},
		{"type":"message","id":"11","timestamp":"2026-12-28T05:02:00.000Z","message":{"role":"user","content":[{"type":"text","text":"Thanks"}]}}
		"""#)
	#expect(turns.count == 2 && turns[0].prompt == Turn.Prompt(text: "Fix it", images: 1))
	#expect(turns[0].work[turns[0].answerStart...].last == .said(id: "10.0", text: "Done.") && turns[0].cost == 0.75 && turns[0].endedAt!.timeIntervalSince(turns[0].startedAt!) == 72)
	#expect(turns[1].work.isEmpty && turns[1].answerStart == 0)
	guard case .thought(_, "Let me look", 40) = turns[0].work[0], case .said(_, "Looking.") = turns[0].work[1] else {
		Issue.record("\(turns[0].work)")
		return
	}
	let steps = turns[0].steps
	#expect(steps.map(\.kind) == [.read, .run, .edit, .edit, .message])
	#expect(steps[0].file == "a.ts" && steps[0].seconds == 2)
	#expect(steps[1].intent == "Run the tests" && steps[1].body == "bun test\nmore" && steps[1].failed && steps[1].seconds == 40)
	#expect(steps[1].output == "start" && steps[1].lastOutput == "boom")
	#expect(steps[2].facts.changes == [Facts.Change(path: "/x/a.ts", diff: "-1|a\n+1|b", added: 1, removed: 1)])
	#expect(steps[3].facts.changes == [Facts.Change(path: "/x/new.ts", diff: "+1|one\n+2|two", added: 2, removed: 0)])
	#expect(steps[4].isRunning && steps[4].body == "Go on")
	let events = turns[0].work.compactMap { if case .event(let event) = $0 { event.kind } else { nil } }
	#expect(events == [.report(Facts.Job(id: "scout", type: "task", status: "completed", output: "# Found")), .jobs([Facts.Job(id: "t", type: "bash", status: "completed", ms: 2000, output: "200 pass")]), .message(from: "scout", text: "Found it")])
}

@Test func colorsCodeCommandsAndOutput() {
	func inks(_ text: String, _ spans: [Span]) -> [String] { spans.map { "\(text[$0.range])=\($0.ink)" } }
	let code = #"const pool = await shared(8); // once"#
	#expect(inks(code, code.spans(as: Language("a.ts"))).filter { !$0.hasSuffix("punctuation") } == ["const=keyword", "await=keyword", "shared=function", "8=number", "// once=comment"])
	let shell = #"cd ~/x && FOO=1 rg -n "a b" $DIR | head -5"#
	#expect(inks(shell, shell.spans(as: .shell)).filter { !$0.hasSuffix("punctuation") } == ["cd=command", "~/x=path", "FOO=variable", "rg=command", "-n=flag", "\"a b\"=string", "$DIR=variable", "head=command", "-5=flag"])
	let output = "✓ 24 pass\nsrc/a.ts:12: error: bad"
	#expect(inks(output, output.outputSpans) == ["✓=good", "24=number", "pass=good", "src/a.ts:12:=path", "error:=bad"])
	// Unfinished code, as it is while it is being written, must end too.
	for text in ["\"open", "/* open", "'", "$", "${", "a\\", "🧪 `", "<div", "@", "#"] {
		for language in [Language.shell, .script, .python, .c, .data, .markup] { _ = text.spans(as: language) }
		_ = text.outputSpans
	}
}

@Test func readsMarkdownWhileItIsStillBeingWritten() {
	let text = """
		## Plan
		Two *steps*:
		- first
		  goes on
		  1. nested

		| a | b |
		|---|:-:|
		| 1 | 2 |

		```swift
		let x = 1
		"""
	#expect(
		MarkdownBlock.blocks(of: text) == [
			.heading(2, "Plan"), .paragraph("Two *steps*:"), .item(depth: 0, marker: "•", "first\ngoes on"),
			.item(depth: 1, marker: "1.", "nested"), .table([["a", "b"], ["1", "2"]], trailing: []), .code(language: "swift", "let x = 1", isNested: false),
		])
	let table = """
		1. One
		   ```sh
		   ls
		   ```
		   - deeper
		2. Two

		> [!NOTE]
		> Mind
		> this

		| Name | Count |
		| --- | ---: |
		| `a \\| b` | 12<br>13 |
		"""
	#expect(
		MarkdownBlock.blocks(of: table) == [
			.item(depth: 0, marker: "1.", "One"), .code(language: "sh", "ls", isNested: true), .item(depth: 1, marker: "•", "deeper"), .item(depth: 0, marker: "2.", "Two"),
			.quote("**Note**\nMind\nthis"), .table([["Name", "Count"], ["`a | b`", "12 \u{2028}13"]], trailing: [1]),
		])
}

/// Some models number their calls from zero in each reply.
@Test func callsOfTheSameNumberKeepTheirOwnResults() throws {
	let turns = try turns(
		#"""
		{"type":"message","id":"1","message":{"role":"assistant","content":[{"type":"toolCall","id":"call_0","name":"bash","arguments":{"command":"one"}}]}},
		{"type":"message","id":"2","message":{"role":"toolResult","toolCallId":"call_0","content":[{"type":"text","text":"first"}]}},
		{"type":"message","id":"2b","message":{"role":"assistant","content":[{"type":"toolCall","id":"call_0","name":"bash","arguments":{"command":"stopped"}}]}},
		{"type":"message","id":"3","message":{"role":"assistant","content":[{"type":"toolCall","id":"call_0","name":"bash","arguments":{"command":"two"}}]}},
		{"type":"message","id":"4","message":{"role":"toolResult","toolCallId":"call_0","content":[{"type":"text","text":"second"}]}},
		{"type":"message","id":"5","message":{"role":"assistant","content":[{"type":"toolCall","id":"call_0","name":"bash","arguments":{"command":"three"}}]}}
		"""#)
	let steps = turns.flatMap(\.steps)
	#expect(steps.map(\.output) == ["first", "", "second", ""] && steps.map(\.isRunning) == [false, true, false, true])
	#expect(Set(steps.map(\.id)).count == 4)
}

/// Turns built entry by entry are the turns of all the entries, also where a tool's result ends a call of an earlier
/// turn; a session reads entries added after the others once each, and all again when one is written again in its place.
@Test @MainActor func turnsBuiltAsEntriesComeAreTheTurnsOfAll() throws {
	let lines = [
		#"{"type":"message","id":"u1","message":{"role":"user","content":[{"type":"text","text":"First"}]}}"#,
		#"{"type":"message","id":"a1","message":{"role":"assistant","content":[{"type":"thinking","thinking":"Look"},{"type":"toolCall","id":"c1","name":"bash","arguments":{"command":"ls"}}]}}"#,
		#"{"type":"message","id":"u2","message":{"role":"user","content":[{"type":"text","text":"Second"}]}}"#,
		#"{"type":"message","id":"r1","message":{"role":"toolResult","toolCallId":"c1","toolName":"bash","content":[{"type":"text","text":"a b"}]}}"#,
		#"{"type":"message","id":"a2","message":{"role":"assistant","content":[{"type":"text","text":"Done"}]}}"#,
	]
	let entries = try lines.map { try JSONDecoder().decode(Entry.self, from: Data($0.utf8)) }
	var building = Turn.Building()
	for (index, entry) in entries.enumerated() {
		building.add(entry)
		#expect(building.turns == Turn.turns(of: Array(entries[...index])))
	}
	#expect(building.turns.first?.steps.first?.result != nil)

	let pc = PairedPC(endpoint: Endpoint(host: "a", port: 1, fingerprint: ""), device: "test-\(UUID().uuidString)", name: "a")
	let copy = LocalCopy(of: pc)
	defer { copy.remove() }
	let session = Session(pid: 1, sessionId: "a", connection: Connection(watching: []) { throw LinkError.disconnected }, copy: copy)
	for line in lines {
		session.receive(try JSONDecoder().decode(Wire.RpcNotification.self, from: Data(#"{"type":"entry","entry":\#(line)}"#.utf8)))
		#expect(session.turns == Turn.turns(of: session.entries))
	}
	// The first answer written again in its place, now with words: read anew.
	let again = #"{"type":"message","id":"a1","message":{"role":"assistant","content":[{"type":"text","text":"Looked"},{"type":"toolCall","id":"c1","name":"bash","arguments":{"command":"ls"}}]}}"#
	session.receive(try JSONDecoder().decode(Wire.RpcNotification.self, from: Data(#"{"type":"entry","entry":\#(again)}"#.utf8)))
	#expect(session.turns == Turn.turns(of: session.entries))
	#expect(session.turns.first?.work.contains { if case .said(_, "Looked") = $0 { true } else { false } } == true)
}
