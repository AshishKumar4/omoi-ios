import Foundation
import OmpRpc
import Synchronization
import Testing

@testable import OmpKit

/// A computer the test speaks for: what the app sends is kept, and what comes back is given by the test or by `respond`.
final class HandLink: Link, Sendable {
	private struct State {
		var frames: [Data] = []
		var waiting: CheckedContinuation<Data?, Never>?
		var isClosed = false
		var isOpen = false
		var opens = 0
		var sent: [Data] = []
	}

	private let state = Mutex(State())
	private let first: [String]
	private let respond: @Sendable (Data) -> [String]
	/// Whether it answers when asked: one that does not is closed, as a socket is.
	private let isAlive: Bool
	/// Whether it answers once reached, as a PC's link does; one that does not answers once opened, as a process.
	private let greets: Bool
	/// What opening it waits for, as the proof does for the network.
	private let opening: @Sendable () async -> Void

	init(first: [String], alive: Bool = true, greets: Bool = true, respond: @escaping @Sendable (Data) -> [String] = { _ in [] }, opening: @escaping @Sendable () async -> Void = {}) {
		self.first = first
		self.isAlive = alive
		self.greets = greets
		self.opening = opening
		self.respond = respond
	}

	func open() async throws {
		state.withLock {
			$0.isOpen = true
			$0.opens += 1
		}
		await opening()
		give(first)
	}

	/// How often it was opened.
	var opens: Int { state.withLock { $0.opens } }

	/// It proved itself: what a paired PC's link does in `open`.
	var wasOpened: Bool { state.withLock { $0.isOpen } }
	var isClosed: Bool { state.withLock { $0.isClosed } }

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

	func answers(within _: Double) async -> Bool { isAlive }
	var answersWhenReached: Bool { greets }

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

	/// Everything sent, in its order.
	var frames: [[String: Any]] { state.withLock { $0.sent }.compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } }

	/// The requests to the hub itself of this op, in their order.
	func sent(op: String) -> [[String: Any]] {
		state.withLock { $0.sent }.compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }.filter { $0["op"] as? String == op }
	}

	/// How many frames with this field were sent.
	func count(with key: String) -> Int {
		state.withLock { $0.sent }.count { (try? JSONSerialization.jsonObject(with: $0) as? [String: Any])?[key] != nil }
	}

	/// What was sent to the sessions as messages.
	var prompts: [String] { sessionFrames.filter { $0["type"] as? String == "prompt" }.compactMap { $0["message"] as? String } }

	/// What was sent for session `pid`, in its order: an `op` naming it or a frame of it, by its `type`.
	func sent(for pid: Int) -> [String] {
		state.withLock { $0.sent }.compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }.compactMap { frame in
			if frame["pid"] as? Int == pid { return frame["op"] as? String }
			if frame["s"] as? Int == pid { return (frame["f"] as? [String: Any])?["type"] as? String }
			return nil
		}
	}

	var sessionFrames: [[String: Any]] {
		state.withLock { $0.sent }.compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }.compactMap { $0["f"] as? [String: Any] }
	}
}

let ready = #"{"t":"ready","name":"test","v":1}"#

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

/// Waits for what the fake computer makes happen. The bound only ends a test that hangs: a passing one goes on at
/// once, and on a PC busy with other work the main actor can wait seconds for its turn.
@MainActor func until(_ what: String, seconds: Double = 30, for condition: () -> Bool) async throws {
	let end = Date.now.addingTimeInterval(seconds)
	while !condition() {
		try #require(Date.now < end, "\(what)")
		try await Task.sleep(for: .milliseconds(10))
	}
}

/// The copy of a conversation as the shared core wrote it on disk, in the format the apps before it wrote.
struct Kept: Decodable {
	struct Message: Decodable {
		struct Change: Decodable { var text: String }
		var id: String
		var text: String
		var isTaken: Bool?
		var editing: Change?
	}
	struct Words: Decodable { var submission: String }
	/// A change its cut entry could not tell of.
	struct Open: Decodable { var edit: Message.Change }
	var outbox: [Message]
	var editsNotTaken: [Words]?
	var editsUnsettled: [Open]?

	/// As it was saved last, also while that is still being written.
	init?(_ name: String, _ conversation: String) {
		guard case .bytes(let bytes) = LocalCopy(id: name).found(conversation), let kept = try? JSONDecoder().decode(Kept.self, from: bytes) else { return nil }
		self = kept
	}
}

@MainActor func computer(_ link: HandLink, copy: String = "test-\(UUID().uuidString)") -> Remote {
	Remote(name: "test", copy: copy, connection: Connection(watching: []) { link })
}

/// The answer to a follow is what the session was as it answered: a frame that came after it is newer. The connection
/// receives at a higher priority than the follow asks, as when the app comes back to the front.
@Test @MainActor func aFollowAnswerTakesItsPlaceAmongTheFrames() async throws {
	for _ in 0..<10 {
		let link = HandLink(first: [ready, sessions([(7, "a")])])
		let remote = computer(link)
		await Task(priority: .high) { await remote.start() }.value
		try await until("the list") { remote.isCurrent }
		let session = remote.session(7)
		try await until("the follow") { !link.requests("follow").isEmpty }
		link.give([followed(link.requests("follow")[0], in: 7, conversation: "a", entries: ["before"]), entry("after", in: 7)])
		try await until("the snapshot") { session.conversation.isCurrent }
		try await Task.sleep(for: .milliseconds(20))
		#expect(session.conversation.entries.map(\.id) == ["before", "after"])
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
	try await until("the session") { session.conversation.isCurrent }
	first.close()
	try await until("the loss") { !session.conversation.isCurrent }
	session.conversation.send("after the loss")
	try await until("the new list") { remote.isCurrent }
	try await Task.sleep(for: .seconds(2))
	listed.set()
	second.give([sessions([(7, "a")])])
	try await until("the session again") { session.conversation.isCurrent }
	try await until("the message") { second.prompts == ["after the loss"] }
	await remote.forget()
}

/// What waits in a copy goes out once its session is in the list, also one that comes late and is not among the first
/// that are warmed.
@Test @MainActor func whatWaitsGoesOnceItsSessionIsListed() async throws {
	let name = "test-\(UUID().uuidString)"
	let copy = LocalCopy(id: name)
	try await copy.save(Data(#"{"entries":[],"hasMore":false,"outbox":[{"id":"\#(UUID().uuidString)","text":"kept","images":[]}]}"#.utf8), of: "late")
	let link = HandLink(first: [ready, sessions([])], respond: answering([1: "a", 2: "b", 3: "c", 4: "d", 5: "e", 6: "f", 8: "late"]))
	let remote = computer(link, copy: name)
	await remote.start()
	try await until("the empty list of a PC that just started") { remote.isCurrent }
	// Six newer ones are warmed first.
	link.give([sessions([(1, "a"), (2, "b"), (3, "c"), (4, "d"), (5, "e"), (6, "f"), (8, "late")])])
	try await until("the kept message") { link.prompts == ["kept"] }
	try await until("the copy with it taken") { Kept(name, "late")?.outbox.map(\.isTaken) == [true] }
	await remote.forget()
}

/// A message is only sent once the copy says so: one that could not be written down would go out again after a restart.
@Test @MainActor func whatCannotBeWrittenDownIsNotSent() async throws {
	let name = "test-\(UUID().uuidString)"
	let link = HandLink(first: [ready, sessions([(9, "c")])], respond: answering([9: "c"]))
	let remote = computer(link, copy: name)
	await remote.start()
	let session = remote.session(9)
	try await until("the session") { session.conversation.isCurrent }
	// A folder where its file goes: nothing can be written there.
	let file = LocalCopy(id: name).file(of: "c")
	try FileManager.default.createDirectory(at: file.appending(path: "in the way"), withIntermediateDirectories: true)
	session.conversation.send("not written down")
	try await until("the try") { session.conversation.outbox.first?.waits != nil }
	#expect(link.prompts.isEmpty)
	#expect(session.conversation.outbox.map(\.sent) == [false])
	// It goes by itself once it can be written.
	try FileManager.default.removeItem(at: file)
	try await until("the message", seconds: 10) { link.prompts == ["not written down"] }
	try await until("its end") { session.conversation.outbox.map(\.isTaken) == [true] }
	await remote.forget()
}

/// A message is kept the moment it is sent: the app's save, as before it sleeps or quits, has it on disk though its
/// session has not answered yet (review, P0).
@Test @MainActor func aMessageSentIsOnDiskOnceTheAppSaved() async throws {
	let name = "test-\(UUID().uuidString)"
	let link = HandLink(first: [ready, sessions([(9, "c")])], respond: answering([9: "c"]))
	let remote = computer(link, copy: name)
	await remote.start()
	let session = remote.session(9)
	try await until("the session") { session.conversation.isCurrent }
	session.conversation.send("kept at once")
	await remote.save()
	let bytes = try Data(contentsOf: LocalCopy(id: name).file(of: "c"))
	#expect(String(decoding: bytes, as: UTF8.self).contains("kept at once"))
	await remote.forget()
}

private let starting = #"{"t":"sessions","sessions":[{"pid":5,"project":"/a","status":"idle","since":1,"runningAgents":0,"controllable":true}]}"#

/// A session still starting does not know its conversation: what is written there waits, noted by its process and
/// folder, and goes once the conversation is known and the message is noted under it.
@Test @MainActor func aMessageToAStartingSessionWaitsUntilItCanBeNoted() async throws {
	let name = "test-\(UUID().uuidString)"
	let link = HandLink(first: [ready, starting]) { data in
		guard let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let pid = frame["s"] as? Int,
			let command = frame["f"] as? [String: Any], let id = command["id"] as? String
		else { return [] }
		switch command["type"] as? String {
		case "follow": return [#"{"s":\#(pid),"f":{"type":"response","id":"\#(id)","command":"follow","success":true,"data":{"entries":[],"reset":true,"hasMore":false,"status":{}}}}"#]
		case "prompt": return [#"{"s":\#(pid),"f":{"type":"response","id":"\#(id)","command":"prompt","success":true}}"#]
		default: return []
		}
	}
	let remote = computer(link, copy: name)
	await remote.start()
	let session = remote.session(5)
	try await until("the session") { session.conversation.isCurrent }
	session.conversation.send("first words")
	try await until("the wait") { session.conversation.outbox.first?.isStarting == true }
	let copy = LocalCopy(id: name)
	await copy.flush()
	#expect(link.prompts.isEmpty)
	#expect(copy.startingNotes().map { "\($0.note.pid) \($0.note.folder ?? "") \($0.note.text)" } == ["5 /a first words"])

	// Its conversation is known now.
	link.give([#"{"s":5,"f":{"type":"status","status":{"sessionId":"n1"}}}"#])
	try await until("the message") { link.prompts == ["first words"] }
	// The PC took it; it stays on screen until the conversation shows it.
	try await until("its end") { session.conversation.outbox.map(\.isTaken) == [true] }
	await copy.flush()
	#expect(copy.startingNotes().isEmpty)
	await remote.forget()
}

/// After a restart, what was written for a starting session is a draft: in the composer of the session with that process
/// and folder, or for a new session in its folder. It never goes out by itself: the process may hold another
/// conversation by then.
@Test @MainActor func whatWasWrittenBeforeARestartIsADraft() async throws {
	let name = "test-\(UUID().uuidString)"
	let copy = LocalCopy(id: name)
	for (pid, folder, text) in [(5, "/a", "kept words"), (6, "/gone", "for a new one")] {
		copy.note(Data(#"{"pid":\#(pid),"folder":"\#(folder)","messages":[{"id":"\#(UUID().uuidString)","text":"\#(text)","images":[]}]}"#.utf8), of: pid)
	}
	await copy.flush()
	let link = HandLink(first: [ready, starting.replacing(#""pid":5,"#, with: #""pid":5,"sessionId":"x","#)], respond: answering([5: "x"]))
	let remote = computer(link, copy: name)
	await remote.start()
	try await until("the list") { remote.isCurrent }
	let session = remote.session(5)
	try await until("the session") { session.conversation.isCurrent }
	#expect(remote.draftsForNewSessions.map(\.text) == ["for a new one"])
	let draft = try #require(session.conversation.takeDraft())
	#expect(draft.text == "kept words" && session.conversation.outbox.isEmpty && session.conversation.takeDraft() == nil)
	// Until it is sent or let go, a quit does not lose it, and it counts as not sent.
	await copy.flush()
	#expect(copy.startingNotes().map(\.note.pid).sorted() == [5, 6])
	let unsent = await remote.unsent()
	#expect(unsent == 2)
	// A command of a button is not the draft: its note stays.
	session.conversation.send("/plan")
	await session.conversation.caughtUp()
	await copy.flush()
	#expect(copy.startingNotes().map(\.note.pid).sorted() == [5, 6])
	// Sent from the composer, its note goes once the message is noted in its conversation in its place.
	session.conversation.send(draft.text, isComposed: true)
	try await until("its note goes") { copy.startingNotes().map(\.note.pid) == [6] }
	#expect(Kept(name, "x")?.outbox.map(\.text).contains("kept words") == true || link.prompts.contains("kept words"))
	await remote.forget()
}

/// A computer that will not open a session (it has as many open for this app as it allows) is not asked again and again:
/// each try waits twice as long as the one before.
@Test @MainActor func aRefusedOpeningIsNotAskedForAgainAtOnce() async throws {
	let link = HandLink(first: [ready, sessions([(7, "a")])]) { data in
		guard let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any], frame["op"] as? String == "open", let pid = frame["pid"] as? Int else { return [] }
		return [#"{"t":"closed","pid":\#(pid)}"#]
	}
	let remote = computer(link)
	await remote.start()
	try await until("the list") { remote.isCurrent }
	let session = remote.session(7)
	// Warming may have asked once already, before the session was opened.
	try await Task.sleep(for: .seconds(0.5))
	let first = link.sent(op: "open").count
	try await Task.sleep(for: .seconds(3))
	// After a refusal, once after 2 s, and none more before 2 + 4 s.
	#expect(first <= 2 && link.sent(op: "open").count <= first + 1)
	#expect(!session.conversation.isCurrent)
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
	try await until("the list") { remote.isCurrent }
	let session = remote.session(7)
	try await until("the follow") { session.conversation.isCurrent }
	func sends(_ text: String) async throws {
		let before = link.prompts.count
		session.conversation.send(text, images: text.isEmpty ? [Data([1, 2, 3])] : [])
		try await until("it goes out") { link.prompts.count == before + 1 && session.conversation.state.isSettled }
	}

	// The PC has it, and the conversation does not: it stays, also on disk, and does not keep the session open.
	try await sends("one")
	#expect(session.conversation.outbox.map(\.text) == ["one"] && session.conversation.outbox[0].isTaken && session.conversation.state.isSettled)
	try await until("on disk, taken") { Kept(copy, "a")?.outbox.map(\.isTaken) == [true] }
	// Nothing told of it when the PC tells all anew, and it does not go out twice.
	link.give([#"{"s":7,"f":{"type":"snapshot","snapshot":{"entries":[],"reset":false,"hasMore":false,"status":{"sessionId":"a"}}}}"#])
	try await Task.sleep(for: .milliseconds(50))
	#expect(session.conversation.outbox.map(\.text) == ["one"] && link.prompts == ["one"])
	link.give([user("u1", "one")])
	try await until("its entry") { session.conversation.entries.last?.id == "u1" }
	#expect(session.conversation.outbox.isEmpty)

	// The line on the PC shows it from here on.
	try await sends("two")
	link.give([inLine("two")])
	try await until("the line") { session.conversation.outbox.isEmpty }

	// In other words, as a template is: the answer tells that it is in there.
	try await sends("/template three")
	link.give([user("u3", "what the template says")])
	try await until("its entry") { session.conversation.entries.last?.id == "u3" }
	link.give([entry("answer", in: 7)])
	try await until("the answer") { session.conversation.outbox.isEmpty }

	// Pictures only: no text finds it; the answer in a snapshot after a break ends it, as one that comes by itself.
	try await sends("")
	#expect(session.conversation.outbox.map(\.isTaken) == [true])
	let pictures = #"{"type":"message","id":"u4","message":{"role":"user","content":[{"type":"image","data":"","mimeType":"image/jpeg"}]}}"#
	link.give([#"{"s":7,"f":{"type":"snapshot","snapshot":{"entries":[\#(pictures),\#(message("after-pictures"))],"reset":false,"hasMore":false,"status":{"sessionId":"a"}}}}"#])
	try await until("the answer in the snapshot") { session.conversation.outbox.isEmpty }

	// A command never shows.
	try await sends("/compact now")
	#expect(session.conversation.outbox.isEmpty)
	LocalCopy(id: copy).remove()
}

/// A session resumed in another process while the line was gone goes on there: it is followed there once, as the one it
/// was, and not begun a second time by what is brought up to date ahead.
@Test @MainActor func anOpenSessionResumedElsewhereIsFollowedThereOnce() async throws {
	let first = HandLink(first: [ready, sessions([(7, "a")])], respond: answering([7: "a"]))
	// The computer knows no process 7 any more.
	let follows = answering([8: "a"])
	let second = HandLink(first: [ready, sessions([(8, "a")])]) { data in
		(try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["s"] as? Int == 7 ? [#"{"t":"closed","pid":7}"#] : follows(data)
	}
	let links = Links([first, second])
	let remote = Remote(name: "test", copy: "test-\(UUID().uuidString)", connection: Connection(watching: []) { try links.next() })
	await remote.start()
	let session = remote.session(7)
	try await until("the session") { session.isCurrent }
	first.close()
	try await until("the loss") { !session.isCurrent }
	session.send("after the loss")
	try await until("the session in its new process") { session.isCurrent && session.pid == 8 }
	try await until("what waited") { second.prompts == ["after the loss"] }
	try await Task.sleep(for: .milliseconds(200))
	#expect(remote.session(8) === session)
	#expect(second.frames.count { $0["s"] as? Int == 8 && ($0["f"] as? [String: Any])?["type"] as? String == "follow" } == 1)
	#expect(second.prompts == ["after the loss"])
	await remote.forget()
}

/// A session being warmed whose follow the computer answers early, while it asks the session, and then closes: it is not
/// current, so it is not kept as one that sends by itself; what it has kept goes as any kept one (review, P1).
@Test @MainActor func aWarmedSessionClosedAfterAnEarlyAnswerLeavesNothingBehind() async throws {
	let name = "test-\(UUID().uuidString)"
	try await LocalCopy(id: name).save(Data(#"{"entries":[],"hasMore":false,"outbox":[{"id":"\#(UUID().uuidString)","text":"kept","images":[]}]}"#.utf8), of: "a")
	let early = Flag()
	let follows = answering([7: "a"])
	let link = HandLink(first: [ready, sessions([(7, "a")])]) { data in
		guard !early.isSet, let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let command = frame["f"] as? [String: Any],
			command["type"] as? String == "follow", let id = command["id"] as? String
		else { return follows(data) }
		early.set()
		let snapshot = #"{"entries":[],"reset":true,"hasMore":false,"status":{"sessionId":"a","asking":true}}"#
		return [#"{"s":7,"f":{"type":"response","id":"\#(id)","command":"follow","success":true,"data":\#(snapshot)}}"#, #"{"t":"closed","pid":7}"#]
	}
	let remote = computer(link, copy: name)
	await remote.start()
	try await until("the kept message", seconds: 15) { link.prompts == ["kept"] }
	await remote.forget()
}

/// A conversation with something kept to send, whose first follow the computer refuses: it goes out all the same.
@Test @MainActor func whatIsKeptGoesOutAfterAFollowThatFailed() async throws {
	let name = "test-\(UUID().uuidString)"
	try await LocalCopy(id: name).save(Data(#"{"entries":[],"hasMore":false,"outbox":[{"id":"\#(UUID().uuidString)","text":"kept","images":[]}]}"#.utf8), of: "a")
	let refused = Flag()
	let follows = answering([7: "a"])
	let link = HandLink(first: [ready, sessions([(7, "a")])]) { data in
		guard !refused.isSet, let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let command = frame["f"] as? [String: Any],
			command["type"] as? String == "follow", let id = command["id"] as? String
		else { return follows(data) }
		refused.set()
		return [#"{"s":7,"f":{"type":"response","id":"\#(id)","command":"follow","success":false,"error":"busy"}}"#]
	}
	let remote = computer(link, copy: name)
	await remote.start()
	try await until("the kept message") { link.prompts == ["kept"] }
	await remote.forget()
}
