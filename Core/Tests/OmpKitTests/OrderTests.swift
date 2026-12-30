import Foundation
import OmpRpc
import Synchronization
import Testing

@testable import OmpKit

/// A computer the test speaks for: what the app sends is kept, and what comes back is given by the test or by `respond`.
private final class HandLink: Link, Sendable {
	private struct State {
		var frames: [Data] = []
		var waiting: CheckedContinuation<Data?, Never>?
		var isClosed = false
		var sent: [Data] = []
	}

	private let state = Mutex(State())
	private let first: [String]
	private let respond: @Sendable (Data) -> [String]

	init(first: [String], respond: @escaping @Sendable (Data) -> [String] = { _ in [] }) {
		self.first = first
		self.respond = respond
	}

	func open() async throws { give(first) }

	func give(_ frames: [String]) {
		for frame in frames {
			let waiting = state.withLock { state in
				defer { state.waiting = nil }
				if state.waiting == nil { state.frames.append(Data(frame.utf8)) }
				return state.waiting
			}
			waiting?.resume(returning: Data(frame.utf8))
		}
	}

	func send(_ json: Data) async throws {
		state.withLock { $0.sent.append(json) }
		give(respond(json))
	}

	func receive() async throws -> Data {
		let next: Data? = await withCheckedContinuation { waiting in
			let ready: Data?? = state.withLock { state in
				if !state.frames.isEmpty { return .some(state.frames.removeFirst()) }
				if state.isClosed { return .some(nil) }
				state.waiting = waiting
				return nil
			}
			if let ready { waiting.resume(returning: ready) }
		}
		guard let next else { throw LinkError.disconnected }
		return next
	}

	func answers(within _: Double) async -> Bool { true }

	func close() {
		let waiting = state.withLock { state in
			state.isClosed = true
			defer { state.waiting = nil }
			return state.waiting
		}
		waiting?.resume(returning: nil)
	}

	/// The ids of the requests of this type to a session, in their order.
	func requests(_ type: String) -> [String] { sessionFrames.filter { $0["type"] as? String == type }.compactMap { $0["id"] as? String } }

	/// What was sent to the sessions as messages.
	var prompts: [String] { sessionFrames.filter { $0["type"] as? String == "prompt" }.compactMap { $0["message"] as? String } }

	private var sessionFrames: [[String: Any]] {
		state.withLock { $0.sent }.compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }.compactMap { $0["f"] as? [String: Any] }
	}
}

private let ready = #"{"t":"ready","name":"test","v":1}"#

private func sessions(_ list: [(pid: Int, conversation: String)]) -> String {
	let items = list.map {
		#"{"pid":\#($0.pid),"sessionId":"\#($0.conversation)","project":"/a","status":"idle","since":\#(100 - $0.pid),"runningAgents":0,"controllable":true}"#
	}
	return #"{"t":"sessions","sessions":[\#(items.joined(separator: ","))]}"#
}

private func message(_ id: String) -> String {
	#"{"type":"message","id":"\#(id)","message":{"role":"assistant","content":[{"type":"text","text":"\#(id)"}]}}"#
}

private func entry(_ id: String, in pid: Int) -> String { #"{"s":\#(pid),"f":{"type":"entry","entry":\#(message(id))}}"# }

/// What a session answers a follow when it cannot tell what is new: its newest entries.
private func followed(_ request: String, in pid: Int, conversation: String, entries: [String] = []) -> String {
	let snapshot = #"{"entries":[\#(entries.map(message).joined(separator: ","))],"reset":true,"hasMore":false,"status":{"sessionId":"\#(conversation)"}}"#
	return #"{"s":\#(pid),"f":{"type":"response","id":"\#(request)","command":"follow","success":true,"data":\#(snapshot)}}"#
}

/// A PC whose sessions answer each follow, and take each message.
private func answering(_ conversations: [Int: String]) -> @Sendable (Data) -> [String] {
	{ data in
		guard let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let pid = frame["s"] as? Int,
			let command = frame["f"] as? [String: Any], let id = command["id"] as? String
		else { return [] }
		switch command["type"] as? String {
		case "follow": return [followed(id, in: pid, conversation: conversations[pid] ?? "unknown")]
		case "prompt": return [#"{"s":\#(pid),"f":{"type":"response","id":"\#(id)","command":"prompt","success":true}}"#]
		default: return []
		}
	}
}

@MainActor private func wait(_ what: String, seconds: Double = 5, for condition: () -> Bool) async throws {
	let end = Date.now.addingTimeInterval(seconds)
	while !condition() {
		try #require(Date.now < end, "\(what)")
		try await Task.sleep(for: .milliseconds(10))
	}
}

@MainActor private func computer(_ link: HandLink, copy: String = "test-\(UUID().uuidString)") -> Remote {
	Remote(name: "test", copy: copy, connection: Connection(watching: []) { link })
}

/// The answer to a follow is what the session was as it answered: a frame that came after it is newer. The connection
/// receives at a higher priority than the follow asks, as when the app comes back to the front.
@Test @MainActor func aFollowAnswerTakesItsPlaceAmongTheFrames() async throws {
	for _ in 0..<10 {
		let link = HandLink(first: [ready, sessions([(7, "a")])])
		let remote = computer(link)
		await Task(priority: .high) { await remote.start() }.value
		try await wait("the list") { remote.isCurrent }
		let session = remote.session(7)
		try await wait("the follow") { !link.requests("follow").isEmpty }
		link.give([followed(link.requests("follow")[0], in: 7, conversation: "a", entries: ["before"]), entry("after", in: 7)])
		try await wait("the snapshot") { session.isCurrent }
		try await Task.sleep(for: .milliseconds(20))
		#expect(session.entries.map(\.id) == ["before", "after"])
		await remote.forget()
	}
}

/// The links of one connection after another.
private final class Links: Sendable {
	private let links: Mutex<[HandLink]>
	init(_ links: [HandLink]) { self.links = Mutex(links) }
	func next() throws -> HandLink { try links.withLock { links in try #require(links.first.map { _ in links.removeFirst() }) } }
}

private final class Flag: Sendable {
	private let value = Mutex(false)
	var isSet: Bool { value.withLock { $0 } }
	func set() { value.withLock { $0 = true } }
}

/// After a reconnect the PC's first list can lack a session that comes back in it a moment later, whenever that is: an
/// open session is followed again then, and what waits in it goes out.
@Test @MainActor func anOpenSessionIsFollowedOnceItIsListedAgain() async throws {
	let first = HandLink(first: [ready, sessions([(7, "a")])], respond: answering([7: "a"]))
	// The PC has just started: the session joins its list later, and is unknown until then.
	let listed = Flag()
	let follows = answering([7: "a"])
	let second = HandLink(first: [ready, sessions([])]) { data in
		guard !listed.isSet else { return follows(data) }
		return (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["f"] == nil ? [] : [#"{"t":"closed","pid":7}"#]
	}
	let links = Links([first, second])
	let remote = Remote(name: "test", copy: "test-\(UUID().uuidString)", connection: Connection(watching: []) { try links.next() })
	await remote.start()
	let session = remote.session(7)
	try await wait("the session") { session.isCurrent }
	first.close()
	try await wait("the loss") { !session.isCurrent }
	session.send("after the loss")
	try await wait("the new list") { remote.isCurrent }
	try await Task.sleep(for: .seconds(2))
	listed.set()
	second.give([sessions([(7, "a")])])
	try await wait("the session again") { session.isCurrent }
	try await wait("the message") { second.prompts == ["after the loss"] }
	await remote.forget()
}

/// What waits in a copy goes out once its session is in the list, also one that comes late and is not among the first
/// that are warmed.
@Test @MainActor func whatWaitsGoesOnceItsSessionIsListed() async throws {
	let name = "test-\(UUID().uuidString)"
	let copy = LocalCopy(id: name)
	copy.save(LocalCopy.Conversation(entries: [], hasMore: false, outbox: [Pending(text: "kept")]), of: "late")
	await copy.flush()
	let link = HandLink(first: [ready, sessions([])], respond: answering([1: "a", 2: "b", 3: "c", 4: "d", 5: "e", 6: "f", 8: "late"]))
	let remote = computer(link, copy: name)
	await remote.start()
	try await wait("the empty list of a PC that just started") { remote.isCurrent }
	// Six newer ones are warmed first.
	link.give([sessions([(1, "a"), (2, "b"), (3, "c"), (4, "d"), (5, "e"), (6, "f"), (8, "late")])])
	try await wait("the kept message") { link.prompts == ["kept"] }
	try await wait("the copy without it") { copy.conversation("late")?.outbox.isEmpty == true }
	await remote.forget()
}

/// A message is only sent once the copy says so: one that could not be written down would go out again after a restart.
@Test @MainActor func whatCannotBeWrittenDownIsNotSent() async throws {
	let name = "test-\(UUID().uuidString)"
	let link = HandLink(first: [ready, sessions([(9, "c")])], respond: answering([9: "c"]))
	let remote = computer(link, copy: name)
	await remote.start()
	let session = remote.session(9)
	try await wait("the session") { session.isCurrent }
	// A folder where its file goes: nothing can be written there.
	let file = LocalCopy(id: name).file(of: "c")
	try FileManager.default.createDirectory(at: file.appending(path: "in the way"), withIntermediateDirectories: true)
	session.send("not written down")
	try await wait("the try") { session.outbox.first?.unwritten != nil }
	#expect(link.prompts.isEmpty)
	#expect(session.outbox.map(\.sent) == [false])
	// It goes by itself once it can be written.
	try FileManager.default.removeItem(at: file)
	try await wait("the message", seconds: 10) { link.prompts == ["not written down"] }
	try await wait("its end") { session.outbox.map(\.isTaken) == [true] }
	await remote.forget()
}

/// A session can take a message long before it writes it down: it compacts first, or is slow to begin.
@Test @MainActor func aMessageStaysUntilTheConversationShowsIt() async throws {
	func user(_ id: String, _ text: String) -> String {
		#"{"s":7,"f":{"type":"entry","entry":{"type":"message","id":"\#(id)","message":{"role":"user","content":[{"type":"text","text":"\#(text)"}]}}}}"#
	}
	func inLine(_ texts: String...) -> String {
		#"{"s":7,"f":{"type":"status","status":{"steering":[\#(texts.map { "\"\($0)\"" }.joined(separator: ","))]}}}"#
	}
	let answer = answering([7: "a"])
	let link = HandLink(first: [ready, sessions([(7, "a")])]) { data in
		guard String(decoding: data, as: UTF8.self).contains("compact now") else { return answer(data) }
		return answer(data).map { $0.replacing(#""success":true"#, with: #""success":true,"data":{"agentInvoked":false}"#) }
	}
	let copy = "test-\(UUID().uuidString)"
	let remote = computer(link, copy: copy)
	await remote.start()
	try await wait("the list") { remote.isCurrent }
	let session = remote.session(7)
	try await wait("the follow") { session.isCurrent }
	func sends(_ text: String) async throws {
		let before = link.prompts.count
		session.send(text)
		try await wait("it goes out") { link.prompts.count == before + 1 && session.inFlight == nil }
	}

	// The PC has it, and the conversation does not: it stays, and is not among what would go out after a restart.
	try await sends("one")
	#expect(session.outbox.map(\.text) == ["one"] && session.outbox[0].isTaken && !session.isSending)
	await LocalCopy(id: copy).flush()
	#expect(LocalCopy(id: copy).conversation("a")?.outbox.isEmpty == true)
	// Nothing told of it when the PC tells all anew, and it does not go out twice.
	link.give([#"{"s":7,"f":{"type":"snapshot","snapshot":{"entries":[],"reset":false,"hasMore":false,"status":{"sessionId":"a"}}}}"#])
	try await Task.sleep(for: .milliseconds(50))
	#expect(session.outbox.map(\.text) == ["one"] && link.prompts == ["one"])
	link.give([user("u1", "one")])
	try await wait("its entry") { session.entries.last?.id == "u1" }
	#expect(session.outbox.isEmpty)

	// The line on the PC shows it from here on.
	try await sends("two")
	link.give([inLine("two")])
	try await wait("the line") { session.outbox.isEmpty }

	// In other words, as a template is: the answer tells that it is in there.
	try await sends("/template three")
	link.give([user("u3", "what the template says")])
	try await wait("its entry") { session.entries.last?.id == "u3" }
	link.give([entry("answer", in: 7)])
	try await wait("the answer") { session.outbox.isEmpty }

	// A command never shows.
	try await sends("/compact now")
	#expect(session.outbox.isEmpty)
	LocalCopy(id: copy).remove()
}
