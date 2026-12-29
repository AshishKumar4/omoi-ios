import Foundation
import OmpRpc
import Testing

@testable import OmpKit

/// The frames the service lane recorded from a real `omp remote stdio` (`test/remote/fixtures` of the fork).
private let fixtures = ProcessInfo.processInfo.environment["OMP_FIXTURES"].map { URL(filePath: $0, directoryHint: .isDirectory) }

private struct Recorded: Decodable {
	var from: String
	/// The frame, as it went over the wire.
	var json: Data

	private enum Key: String, CodingKey { case from, frame }

	init(from decoder: any Decoder) throws {
		let object = try decoder.container(keyedBy: Key.self)
		from = try object.decode(String.self, forKey: .from)
		json = try JSONEncoder().encode(try object.decode(JSONValue.self, forKey: .frame))
	}
}

private func recorded(_ name: String) throws -> [Recorded] {
	let text = try String(contentsOf: try #require(fixtures).appending(path: "\(name).jsonl"), encoding: .utf8)
	return try text.split(separator: "\n").map { try JSONDecoder().decode(Recorded.self, from: Data($0.utf8)) }
}

private struct Head: Decodable {
	var s: Int?
	var t: String?
	var n: Int?
	var v: JSONValue?
}

/// Every frame of the hub decodes into what this app reads it as.
@Test(.enabled(if: fixtures != nil)) func everyRecordedFrameIsUnderstood() throws {
	var counts: [String: Int] = [:]
	for file in ["ready", "sessions", "terminals", "screen"] {
		for frame in try recorded(file) where frame.from == "hub" {
			let head = try JSONDecoder().decode(Head.self, from: frame.json)
			// A session's own frames, which the session reads.
			if head.s != nil { continue }
			switch head.t {
			case "ready": _ = try JSONDecoder().decode(Connection.Ready.self, from: frame.json)
			case "sessions": _ = try JSONDecoder().decode(SessionListChange.self, from: frame.json)
			case "terminals": _ = try JSONDecoder().decode(TerminalListChange.self, from: frame.json)
			case "result", "closed": break
			case nil:
				#expect(head.n != nil, "a frame without t is a step of a screen")
				_ = try JSONDecoder().decode(ScreenStep.self, from: frame.json)
			default: Issue.record("an unknown frame: \(String(decoding: frame.json, as: UTF8.self))")
			}
			counts[head.t ?? "step", default: 0] += 1
		}
	}
	#expect(counts["ready"] ?? 0 > 0 && counts["terminals"] ?? 0 > 0 && counts["step"] ?? 0 > 10)
}

/// The recorded screen, step by step: a prompt, styles and cells of several code points, wide cells, a line that
/// scrolls into history, a title, the clipboard and the bell, the alternate screen, two sizes, another view taking the
/// size, and the end.
@Test(.enabled(if: fixtures != nil)) @MainActor func theRecordedScreenIsDrawnAsTheComputerKeepsIt() throws {
	let remote = Remote(name: "test", copy: "fixture-\(UUID().uuidString)", connection: Connection(watching: []) { throw LinkError.disconnected })
	let frames = try recorded("screen")
	let list = try #require(frames.first { $0.from == "hub" })
	struct Listed: Decodable { var data: [Terminal] }
	let pane = try #require(try JSONDecoder().decode(Listed.self, from: list.json).data.first?.panes.first)
	let screen = Screen(pane, in: remote, sizes: true)
	var clips: [String] = []
	screen.onClip = { clips.append($0) }
	screen.open(columns: 100, rows: 30)
	let view = try #require(screen.view)
	var seen: [Int: String] = [:]
	for frame in frames where frame.from == "hub" {
		guard try JSONDecoder().decode(Head.self, from: frame.json).v == .string("a") else { continue }
		var step = try JSONDecoder().decode(ScreenStep.self, from: frame.json)
		step.v = view
		screen.apply(step)
		seen[step.n] = screen.lines.map(\.text).joined(separator: "\n")
		switch step.n {
		case 3:
			let line = screen.lines[3]
			#expect(line.text == "ok e\u{301} 🇩🇪 日本")
			#expect(line.runs.map(\.cells) == [2, 1, 1, 1, 1, 1, 2] && line.runs.map(\.style) == [2, 0, 0, 0, 1, 0, 1])
			#expect(screen.styles[1]?.width == 2 && screen.styles[2]?.traits == .bold && screen.styles[2]?.foreground == .index(2))
		case 5:
			// The line that left the screen is history now, under its number.
			#expect(screen.top == 37 && screen.history[36]?.text == "32")
		case 6: #expect(screen.bells == 1 && clips == ["hello"] && screen.lines[29].text == "$")
		case 7: #expect(screen.modes.alternate == true && screen.lines[0].text == "full screen")
		case 9: #expect(screen.columns == 90 && screen.rows == 24)
		case 11: #expect(!screen.sizes)
		default: break
		}
	}
	#expect(screen.ended == "closed" && screen.view == nil)
	#expect(seen.count == 12)
}
