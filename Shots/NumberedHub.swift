import AppKit
import OmpKit
import SwiftUI
import Synchronization

/// A made-up PC whose session knows messages by their numbers (CONTRACT 3c, 3e), for the checks of what waits: it takes
/// a numbered message into its line and tells the line in `waiting` with the numbers, before its answer; it changes a
/// message or takes one back by its number; and its session says so in its own `ready`, after each follow. Its session
/// at rest takes a message at once, as an agent that starts a turn: taken, answered, written down. It gives its last
/// entries with the follow and the earlier ones a page at a time, as the PC does.
nonisolated final class NumberedHub: OmpKit.Link, Sendable {
	static let pid = 7

	fileprivate struct Waiting {
		var submission: String
		var text: String
	}

	fileprivate struct State {
		var line: [Waiting] = []
		/// Taken by the agent, and not written down yet: out of the line, still among what the PC took.
		var withAgent: [Waiting] = []
		var prompts: [String] = []
		var isWorking: Bool
		var frames: [Data] = []
		var receiver: CheckedContinuation<Data?, Never>?
		var isClosed = false
	}

	fileprivate let state: Mutex<State>
	/// How a change is answered: false when the agent has the message already.
	private let isChanged: Bool
	/// The conversation, oldest first, as entries in JSON, and their ids.
	private let entries: [String]
	private let ids: [String]
	/// How many of the last entries the follow gives.
	private let shown: Int

	/// - Parameters:
	///   - entries: the conversation, oldest first.
	///   - isWorking: the agent works, so a message waits in its line; at rest it takes the message at once.
	///   - shown: how many of the last entries the follow gives; the others come a page at a time.
	init(changes isChanged: Bool, entries: [String] = NumberedHub.usual, isWorking: Bool = true, shown: Int? = nil) {
		self.isChanged = isChanged
		self.entries = entries
		ids = entries.map { ((try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any])?["id"] as? String ?? "" }
		self.shown = shown ?? entries.count
		state = Mutex(State(isWorking: isWorking))
	}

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
			yield(answer(id, type, #"{"entries":[\#(entries.suffix(shown).joined(separator: ","))],"reset":true,"hasMore":\#(entries.count > shown),"status":\#(status())}"#))
			yield(#"{"s":\#(Self.pid),"f":{"type":"ready","protocolVersion":1,"supportsEditQueuedMessage":true,"supportsRemoveWaitingMessage":true}}"#)
		case "prompt":
			let text = command["message"] as? String ?? ""
			let starts = state.withLock { state in
				state.prompts.append(text)
				guard !state.line.contains(where: { $0.submission == submission }), !state.withAgent.contains(where: { $0.submission == submission }) else { return false }
				// At rest the agent takes it at once and starts its turn with it.
				let starts = !state.isWorking
				if starts { state.withAgent.append(Waiting(submission: submission, text: text)) } else { state.line.append(Waiting(submission: submission, text: text)) }
				state.isWorking = true
				return starts
			}
			// The status that lists it comes before the answer; its entry before the status that drops it (CONTRACT 3c).
			yield(statusFrame())
			yield(answer(id, type, nil))
			if starts {
				let entry: [String: Any] = ["type": "message", "id": "sent-\(submission)", "timestamp": ISO8601DateFormatter().string(from: .now), "message": ["role": "user", "submission": submission, "content": [["type": "text", "text": text]]] as [String: Any]]
				yield(String(decoding: try JSONSerialization.data(withJSONObject: ["s": Self.pid, "f": ["type": "entry", "entry": entry] as [String: Any]] as [String: Any]), as: UTF8.self))
				state.withLock { $0.withAgent.removeAll { $0.submission == submission } }
				yield(statusFrame())
			}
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
		case "get_history_page":
			let end = (command["before"] as? String).flatMap(ids.firstIndex(of:)) ?? 0
			let start = max(0, end - (command["limit"] as? Int ?? 30))
			yield(answer(id, type, #"{"entries":[\#(entries[start..<end].joined(separator: ","))],"leafId":null,"hasMore":\#(start > 0)}"#))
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

	fileprivate func yield(_ frame: String) {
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
		let (line, withAgent, isWorking) = state.withLock { ($0.line, $0.withAgent, $0.isWorking) }
		let taken = (line + withAgent).map { #"{"submission":"\#($0.submission)","text":"\#($0.text)"}"# }.joined(separator: ",")
		let waiting = line.map { #"{"text":"\#($0.text)","kind":"steering","submission":"\#($0.submission)"}"# }.joined(separator: ",")
		let steering = line.map { #""\#($0.text)""# }.joined(separator: ",")
		return #"{"sessionId":"a","title":"Fix the retry bug","working":\#(isWorking),"model":{"provider":"anthropic","id":"o","name":"Opus 5.6"},"taken":[\#(taken)],"waiting":[\#(waiting)],"steering":[\#(steering)]}"#
	}

	fileprivate func statusFrame() -> String { #"{"s":\#(Self.pid),"f":{"type":"status","status":\#(status())}}"# }

	static let usual = [
		#"{"type":"message","id":"u1","timestamp":"2026-12-30T10:00:00Z","message":{"role":"user","content":[{"type":"text","text":"Retries charge twice when the provider times out. Fix it."}]}}"#,
		#"{"type":"message","id":"a1","timestamp":"2026-12-30T10:01:00Z","message":{"role":"assistant","content":[{"type":"text","text":"The retry reuses no idempotency key, so a late answer and its retry both charge. I am adding one key per order and a test with a provider that answers late."}]}}"#,
	]
}

extension NumberedHub {
	/// Its agent begins or ends its work, with nothing else said.
	func tell(isWorking: Bool) {
		state.withLock { $0.isWorking = isWorking }
		yield(statusFrame())
	}

	/// Its session open in the app's window, as the owner sees it: the window, the session and the computer's id.
	@MainActor func opened(width: CGFloat, height: CGFloat) -> (NSWindow, Session, String) {
		let remote = Remote(name: "studio", copy: "hub-\(UUID().uuidString)", connection: Connection(watching: []) { self })
		let computer = Computer(.here, remote: remote)
		Task { await remote.start() }
		let workspace = Workspace()
		workspace.open(.session(computer: computer.id, conversation: "a", pid: Self.pid))
		let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
		window.isReleasedWhenClosed = false
		window.contentView = NSHostingView(rootView: DeskWindow(desk: Desk(computers: [computer]), workspace: workspace).tint(.accent))
		return (window, remote.session(Self.pid), computer.id)
	}
}
