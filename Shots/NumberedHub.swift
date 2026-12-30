import Foundation
import OmpKit
import Synchronization

/// A made-up PC whose session knows messages by their numbers (CONTRACT 3c, 3e), for the checks of what waits: it takes
/// a numbered message into its line and tells the line in `waiting` with the numbers, before its answer; it changes a
/// message or takes one back by its number; and its session says so in its own `ready`, after each follow.
nonisolated final class NumberedHub: Link, Sendable {
	static let pid = 7

	private struct Waiting {
		var submission: String
		var text: String
	}

	private struct State {
		var line: [Waiting] = []
		/// Taken by the agent, and not written down yet: out of the line, still among what the PC took.
		var withAgent: [Waiting] = []
		var prompts: [String] = []
		var frames: [Data] = []
		var receiver: CheckedContinuation<Data?, Never>?
		var isClosed = false
	}

	private let state = Mutex(State())
	/// How a change is answered: false when the agent has the message already.
	private let isChanged: Bool

	init(changes isChanged: Bool) { self.isChanged = isChanged }

	/// The words of every message that went out, in their order.
	var prompts: [String] { state.withLock { $0.prompts } }

	func open() async throws {
		let now = Date.now.timeIntervalSince1970 * 1000
		yield(#"{"t":"ready","name":"studio","v":1,"home":"/home/a"}"#)
		yield(#"{"t":"sessions","sessions":[{"pid":\#(Self.pid),"sessionId":"a","name":"checkout","title":"Fix the retry bug","project":"/home/a/shop","status":"working","since":\#(now - 120_000),"runningAgents":0,"controllable":true}]}"#)
	}

	func send(_ json: Data) async throws {
		guard let frame = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { return }
		guard frame["s"] as? Int == Self.pid, let command = frame["f"] as? [String: Any], let id = command["id"] as? String, let type = command["type"] as? String else {
			if let id = frame["id"] as? String { yield(#"{"t":"result","id":"\#(id)","data":{}}"#) }
			return
		}
		let submission = command["submission"] as? String ?? ""
		switch type {
		case "follow":
			yield(answer(id, type, #"{"entries":[\#(Self.entries)],"reset":true,"hasMore":false,"status":\#(status())}"#))
			yield(#"{"s":\#(Self.pid),"f":{"type":"ready","protocolVersion":1,"supportsEditQueuedMessage":true,"supportsRemoveWaitingMessage":true}}"#)
		case "prompt":
			let text = command["message"] as? String ?? ""
			state.withLock { state in
				state.prompts.append(text)
				if !state.line.contains(where: { $0.submission == submission }) { state.line.append(Waiting(submission: submission, text: text)) }
			}
			// The status that lists it comes before the answer.
			yield(statusFrame())
			yield(answer(id, type, nil))
		case "edit_queued_message":
			let text = command["message"] as? String ?? ""
			// Changed in its place; or the agent has it already: out of the line, still taken until it is written down.
			state.withLock { state in
				guard let index = state.line.firstIndex(where: { $0.submission == submission }) else { return }
				if isChanged { state.line[index].text = text } else { state.withAgent.append(state.line.remove(at: index)) }
			}
			yield(statusFrame())
			yield(answer(id, type, #"{"edited":\#(isChanged)}"#))
		case "remove_waiting_message":
			let isRemoved = state.withLock { state in
				guard let index = state.line.firstIndex(where: { $0.submission == submission }) else { return false }
				state.line.remove(at: index)
				return true
			}
			if isRemoved { yield(statusFrame()) }
			yield(answer(id, type, #"{"removed":\#(isRemoved)}"#))
		case "get_available_commands":
			yield(answer(id, type, #"{"commands":[]}"#))
		default:
			yield(answer(id, type, nil))
		}
	}

	func receive() async throws -> Data {
		let next: Data? = await withCheckedContinuation { receiver in
			let ready: Data?? = state.withLock { state in
				if !state.frames.isEmpty { return .some(state.frames.removeFirst()) }
				if state.isClosed { return .some(nil) }
				state.receiver = receiver
				return nil
			}
			if let ready { receiver.resume(returning: ready) }
		}
		guard let next else { throw LinkError.disconnected }
		return next
	}

	func answers(within _: Double) async -> Bool { true }

	func close() {
		let receiver = state.withLock { state in
			state.isClosed = true
			defer { state.receiver = nil }
			return state.receiver
		}
		receiver?.resume(returning: nil)
	}

	private func yield(_ frame: String) {
		let data = Data(frame.utf8)
		let receiver = state.withLock { state in
			defer { state.receiver = nil }
			if state.receiver == nil { state.frames.append(data) }
			return state.receiver
		}
		receiver?.resume(returning: data)
	}

	private func answer(_ id: String, _ command: String, _ data: String?) -> String {
		#"{"s":\#(Self.pid),"f":{"type":"response","id":"\#(id)","command":"\#(command)","success":true\#(data.map { #","data":\#($0)"# } ?? "")}}"#
	}

	/// The session at work, with its line: numbered (`taken`, `waiting`) and whole (`steering`).
	private func status() -> String {
		let (line, withAgent) = state.withLock { ($0.line, $0.withAgent) }
		let taken = (line + withAgent).map { #"{"submission":"\#($0.submission)","text":"\#($0.text)"}"# }.joined(separator: ",")
		let waiting = line.map { #"{"text":"\#($0.text)","kind":"steering","submission":"\#($0.submission)"}"# }.joined(separator: ",")
		let steering = line.map { #""\#($0.text)""# }.joined(separator: ",")
		return #"{"sessionId":"a","title":"Fix the retry bug","working":true,"model":{"provider":"anthropic","id":"o","name":"Opus 5.6"},"taken":[\#(taken)],"waiting":[\#(waiting)],"steering":[\#(steering)]}"#
	}

	private func statusFrame() -> String { #"{"s":\#(Self.pid),"f":{"type":"status","status":\#(status())}}"# }

	private static let entries = [
		#"{"type":"message","id":"u1","timestamp":"2026-12-30T10:00:00Z","message":{"role":"user","content":[{"type":"text","text":"Retries charge twice when the provider times out. Fix it."}]}}"#,
		#"{"type":"message","id":"a1","timestamp":"2026-12-30T10:01:00Z","message":{"role":"assistant","content":[{"type":"text","text":"The retry reuses no idempotency key, so a late answer and its retry both charge. I am adding one key per order and a test with a provider that answers late."}]}}"#,
	].joined(separator: ",")
}
