import Foundation
import OmpRpc
import Synchronization
import Testing

@testable import OmpKit

/// A computer that outlives the app: its session takes, writes and takes back as the test says, as one that knows
/// numbers (CONTRACT 3c) or as an older one, which ignores them and shows its line instead.
private final class LastingPC: Sendable {
	struct Written { var id: String; var role: String; var text: String; var submission: String? }

	private struct State {
		var conversation: [Written] = [Written(id: "e0", role: "assistant", text: "Ready.")]
		/// Taken and not written yet: for an older one, its line.
		var taken: [(submission: String?, text: String)] = []
		/// Of a follow after a break, only the newest entries come, as after a long turn.
		var newestOnly = false
	}

	let numbers: Bool
	private let state = Mutex(State())

	init(numbers: Bool) { self.numbers = numbers }

	/// How often these words are in the conversation.
	func written(_ text: String) -> Int { state.withLock { $0.conversation.count { $0.role == "user" && $0.text == text } } }

	/// It had the message before the app's end: taken, and maybe written down since.
	func had(_ message: KeptMessage, written: Bool) {
		state.withLock { state in
			let number = numbers ? message.submission : nil
			if written { state.conversation.append(Written(id: "u-\(state.conversation.count)", role: "user", text: message.text, submission: number)) } else { state.taken.append((number, message.text)) }
		}
	}

	/// A long turn after it: the follow after the break brings only the newest entries.
	func goesOn() {
		state.withLock { state in
			for index in 0..<5 { state.conversation.append(Written(id: "a-\(index)", role: "assistant", text: "Step \(index).")) }
			state.newestOnly = true
		}
	}

	func respond(_ data: Data) -> [String] {
		guard let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let command = frame["f"] as? [String: Any], let id = command["id"] as? String else { return [] }
		switch command["type"] as? String {
		case "follow":
			let after = command["after"] as? String
			let (entries, reset, hasMore, status) = state.withLock { state -> ([Written], Bool, Bool, String) in
				let status = self.status(state)
				if state.newestOnly { return (Array(state.conversation.suffix(2)), true, true, status) }
				guard let after, let index = state.conversation.firstIndex(where: { $0.id == after }) else { return (state.conversation, true, false, status) }
				return (Array(state.conversation[(index + 1)...]), false, false, status)
			}
			return [answer(id, #"{"entries":[\#(entries.map(json).joined(separator: ","))],"reset":\#(reset),"hasMore":\#(hasMore),"status":\#(status)}"#)]
		case "get_history_page":
			let before = command["before"] as? String
			let (entries, hasMore) = state.withLock { state -> ([Written], Bool) in
				let end = state.conversation.firstIndex { $0.id == before } ?? state.conversation.count
				let from = max(0, end - 3)
				return (Array(state.conversation[from..<end]), from > 0)
			}
			return [answer(id, #"{"entries":[\#(entries.map(json).joined(separator: ","))],"leafId":null,"hasMore":\#(hasMore)}"#)]
		case "prompt":
			let text = command["message"] as? String ?? ""
			let number = numbers ? command["submission"] as? String : nil
			let status = state.withLock { state -> String? in
				if let number, state.conversation.contains(where: { $0.submission == number }) || state.taken.contains(where: { $0.submission == number }) { return nil }
				state.taken.append((number, text))
				return self.status(state)
			}
			return (status.map { [#"{"s":7,"f":{"type":"status","status":\#($0)}}"#] } ?? []) + [answer(id, "{}")]
		default: return []
		}
	}

	/// The session writes down all it took: each entry first, then the status without it.
	func writes() -> [String] {
		state.withLock { state in
			var frames: [String] = []
			for item in state.taken {
				let entry = Written(id: "u-\(state.conversation.count)", role: "user", text: item.text, submission: item.submission)
				state.conversation.append(entry)
				frames.append(#"{"s":7,"f":{"type":"entry","entry":\#(json(entry))}}"#)
			}
			state.taken = []
			let answer = Written(id: "r-\(state.conversation.count)", role: "assistant", text: "Done.")
			state.conversation.append(answer)
			frames.append(#"{"s":7,"f":{"type":"status","status":\#(status(state))}}"#)
			frames.append(#"{"s":7,"f":{"type":"entry","entry":\#(json(answer))}}"#)
			return frames
		}
	}

	private func status(_ state: State) -> String {
		numbers
			? #"{"sessionId":"a","taken":[\#(state.taken.compactMap(\.submission).map { #"{"submission":"\#($0)","text":"…"}"# }.joined(separator: ","))]}"#
			: #"{"sessionId":"a","steering":[\#(state.taken.map { #""\#($0.text)""# }.joined(separator: ","))]}"#
	}

	private func json(_ entry: Written) -> String {
		let number = entry.submission.map { #","submission":"\#($0)""# } ?? ""
		return #"{"type":"message","id":"\#(entry.id)","message":{"role":"\#(entry.role)","content":[{"type":"text","text":"\#(entry.text)"}]\#(number)}}"#
	}

	private func answer(_ id: String, _ data: String) -> String {
		#"{"s":7,"f":{"type":"response","id":"\#(id)","command":"x","success":true,"data":\#(data)}}"#
	}
}

/// Where the app was when it ended: what its copy says of the message, and what the computer has of it.
private enum Moment: CaseIterable {
	/// Typed, not sent.
	case typed
	/// Sent, and lost on its way.
	case sentAndLost
	/// Sent and taken; the answer, or its writing down, did not come about.
	case answerLost
	/// Taken and listed, and so written down.
	case listed
	/// Written into the conversation meanwhile.
	case writtenMeanwhile
	/// Written meanwhile, and a long turn after it.
	case writtenLongAgo
	/// Taken back at the terminal meanwhile.
	case takenBackMeanwhile
	/// Taken back, and the app wrote that down.
	case takenBackSeen
}

/// A message in the copy, in the words the apps keep it in.
struct KeptMessage: Encodable {
	var id = UUID().uuidString
	var text = "fix the retry bug"
	var images: [String] = []
	var sent = false
	var isNumbered = false
	var isTaken = false
	var isListed = false
	var isTakenBack = false
	var problem: String?
	var submission: String { id }
}

/// The copy of a message as the app left it at that moment, with or without numbers in its session.
private func kept(_ moment: Moment, numbers: Bool) -> KeptMessage {
	var message = KeptMessage()
	switch moment {
	case .typed: break
	case .sentAndLost, .answerLost: (message.sent, message.isNumbered) = (true, numbers)
	case .listed, .writtenMeanwhile, .writtenLongAgo, .takenBackMeanwhile:
		(message.sent, message.isNumbered, message.isTaken, message.isListed) = (true, numbers, true, numbers)
	case .takenBackSeen: (message.isTakenBack, message.problem) = (true, "Taken back at the terminal.")
	}
	return message
}

/// The app ended at each moment of a message's way and opened again, with a session that knows numbers and with an
/// older one: each time the message is in the conversation once, or waits, or the owner is asked; never twice, never
/// lost.
@Test(arguments: [true, false]) @MainActor func aRestartAtAnyMomentNeitherLosesNorDoubles(numbers: Bool) async throws {
	for moment in Moment.allCases {
		let pc = LastingPC(numbers: numbers)
		let message = kept(moment, numbers: numbers)
		switch moment {
		case .answerLost, .listed, .takenBackSeen: if moment != .takenBackSeen { pc.had(message, written: false) }
		case .writtenMeanwhile: pc.had(message, written: true)
		case .writtenLongAgo:
			pc.had(message, written: true)
			pc.goesOn()
		case .typed, .sentAndLost, .takenBackMeanwhile: break
		}
		let name = "test-\(UUID().uuidString)"
		let copy = LocalCopy(id: name)
		let ready0 = #"{"type":"message","id":"e0","message":{"role":"assistant","content":[{"type":"text","text":"Ready."}]}}"#
		let outbox = String(decoding: try JSONEncoder().encode([message]), as: UTF8.self)
		try await copy.save(Data(#"{"entries":[\#(ready0)],"hasMore":false,"leaf":"e0","outbox":\#(outbox)}"#.utf8), of: "a")

		let link = HandLink(first: [ready, #"{"t":"sessions","sessions":[{"pid":7,"sessionId":"a","project":"/a","status":"idle","since":1,"runningAgents":0,"controllable":true}]}"#]) { pc.respond($0) }
		let remote = computer(link, copy: name)
		await remote.start()
		try await until("the list") { remote.isCurrent }
		let session = remote.session(7)
		try await until("the follow, \(moment)") { session.conversation.isCurrent }
		// Nothing more goes out by itself, and what waits for the PC is settled.
		try await until("what goes out, \(moment)") { session.conversation.state.isSettled }
		// The session writes down what it has.
		link.give(pc.writes())
		let outcome: (times: Int, asked: Bool) = switch (moment, numbers) {
		case (.takenBackMeanwhile, true), (.takenBackSeen, _), (.sentAndLost, false): (0, true)
		case (.answerLost, false): (1, true)
		case (.takenBackMeanwhile, false): (0, false)
		default: (1, false)
		}
		try? await until("the outcome, \(moment)", seconds: 10) {
			let held = session.conversation.outbox.first { $0.text == message.text }
			return pc.written(message.text) == outcome.times && (held?.asks == true) == outcome.asked && (outcome.times == 0 || held == nil || held?.problem != nil)
		}

		let times = pc.written(message.text)
		let held = session.conversation.outbox.first { $0.text == message.text }
		#expect(times <= 1, "twice in the conversation, \(moment), numbers: \(numbers)")
		#expect(times == 1 || held != nil, "lost, \(moment), numbers: \(numbers)")
		#expect(times == 0 || held == nil || held?.problem != nil, "in the conversation and still waiting, \(moment), numbers: \(numbers)")
		// Each moment's own outcome: in the conversation once, or the owner asked; what was taken back never goes again.
		let asked = held?.asks == true
		#expect(times == outcome.times && asked == outcome.asked, "\(moment), numbers: \(numbers): \(times) times, asked: \(asked)")
		await remote.forget()
	}
}
