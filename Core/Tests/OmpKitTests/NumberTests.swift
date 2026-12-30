import Foundation
import OmpRpc
import Synchronization
import Testing

@testable import OmpKit

/// A PC that knows messages by their numbers (CONTRACT 3c), in the order the contract gives: the status that lists what
/// it took comes before the answer, an entry before the status that drops it. The test decides what else comes.
private final class NumberedPC: Sendable {
	private struct State {
		var taken: [(submission: String, text: String)] = []
		var inConversation: Set<String> = []
		var prompts: [(text: String, submission: String)] = []
		var lost = Lost.nothing
		var entries: [String] = []
		/// What the agent has begun to read, and is not written down yet.
		var reading: Set<String> = []
		/// The answer to the last removal, the test's to give.
		var removal: String?
		/// Answers to changes are held, until the test gives them or never.
		var holdsEditAnswers = false
		var editAnswers: [String] = []
		/// Entries as they are whole, by their ids.
		var whole: [String: String] = [:]
		/// Asked for a whole entry, it does not answer.
		var withholdsWhole = false
	}

	/// What the break before the answer takes away.
	enum Lost { case nothing, message, answer }

	private let state = Mutex(State())
	let pid = 7

	var prompts: [(text: String, submission: String)] { state.withLock { $0.prompts } }
	var taken: [String] { state.withLock { $0.taken.map(\.submission) } }

	/// The next prompts are lost on their way, or the PC takes them and its answer is lost.
	func loses(_ lost: Lost) { state.withLock { $0.lost = lost } }

	func respond(_ data: Data) -> [String] {
		guard let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any], frame["s"] as? Int == pid,
			let command = frame["f"] as? [String: Any], let id = command["id"] as? String
		else { return [] }
		switch command["type"] as? String {
		case "follow":
			let (taken, entries) = state.withLock { ($0.taken, $0.entries) }
			let snapshot = #"{"entries":[\#(entries.joined(separator: ","))],"reset":true,"hasMore":false,"status":{"sessionId":"a","taken":\#(list(taken)),"waiting":\#(line(taken))}}"#
			return [#"{"s":\#(pid),"f":{"type":"response","id":"\#(id)","command":"follow","success":true,"data":\#(snapshot)}}"#]
		case "prompt":
			let text = command["message"] as? String ?? ""
			let submission = command["submission"] as? String ?? ""
			let (lost, isNew, taken) = state.withLock { state in
				state.prompts.append((text, submission))
				if state.lost == .message { return (state.lost, false, state.taken) }
				let isNew = !state.inConversation.contains(submission) && !state.taken.contains { $0.submission == submission }
				// A command has no number, and is never in what was taken.
				if isNew, !text.hasPrefix("/") { state.taken.append((submission, text)) }
				return (state.lost, isNew, state.taken)
			}
			if lost != .nothing { return [] }
			let answer = #"{"s":\#(pid),"f":{"type":"response","id":"\#(id)","command":"prompt","success":true\#(text.hasPrefix("/compact") ? #","data":{"agentInvoked":false}"# : "")}}"#
			return (isNew && !text.hasPrefix("/") ? [status(taken)] : []) + [answer]
		case "edit_queued_message":
			let submission = command["submission"] as? String ?? ""
			let text = command["message"] as? String ?? ""
			let edited = state.withLock { state in
				guard !state.reading.contains(submission), let at = state.taken.firstIndex(where: { $0.submission == submission }) else { return false }
				state.taken[at].text = text
				return true
			}
			let answer = #"{"s":\#(pid),"f":{"type":"response","id":"\#(id)","command":"edit_queued_message","success":true,"data":{"edited":\#(edited)}}}"#
			return state.withLock { state in
				guard state.holdsEditAnswers else { return [answer] }
				state.editAnswers.append(answer)
				return []
			}
		case "get_entry":
			guard let entry = state.withLock({ state in state.withholdsWhole ? nil : (command["entryId"] as? String).flatMap { state.whole[$0] } }) else { return [] }
			return [#"{"s":\#(pid),"f":{"type":"response","id":"\#(id)","command":"get_entry","success":true,"data":{"entry":\#(entry)}}}"#]
		case "remove_waiting_message":
			let submission = command["submission"] as? String ?? ""
			let (removed, taken) = state.withLock { state in
				guard !state.reading.contains(submission), state.taken.contains(where: { $0.submission == submission }) else { return (false, state.taken) }
				state.taken.removeAll { $0.submission == submission }
				return (true, state.taken)
			}
			let answer = #"{"s":\#(pid),"f":{"type":"response","id":"\#(id)","command":"remove_waiting_message","success":true,"data":{"removed":\#(removed)}}}"#
			state.withLock { $0.removal = answer }
			// The status that drops it comes before the answer.
			return removed ? [status(taken)] : []
		default: return []
		}
	}

	/// The answers to changes are held: lost, unless the test gives them.
	func holdsEditAnswers() { state.withLock { $0.holdsEditAnswers = true } }

	/// The answer to the last change, held.
	func editAnswer() -> [String] { state.withLock { $0.editAnswers.last.map { [$0] } ?? [] } }

	/// Asked for whole entries, it does not answer.
	func withholdsWhole() { state.withLock { $0.withholdsWhole = true } }

	/// What another PC had: its line, its conversation and its entries, as after a restart of the app.
	func adopt(_ other: NumberedPC) {
		let kept = other.state.withLock { $0 }
		state.withLock { state in
			(state.taken, state.inConversation, state.entries, state.whole) = (kept.taken, kept.inConversation, kept.entries, kept.whole)
		}
	}

	/// The held answers to changes, in their order.
	var editAnswers: [String] { state.withLock { $0.editAnswers } }

	/// The agent has begun on it: it cannot be taken out any more. Its line, without it, is told only with the next
	/// status, as the PC tells it once it took the message out.
	func reads(_ submission: String) { state.withLock { _ = $0.reading.insert(submission) } }

	/// The answer to the last removal.
	func removalAnswer() -> [String] { state.withLock { $0.removal.map { [$0] } ?? [] } }

	/// The session writes it down: its entry first, then the status without it. A long one comes cut after `cut` units,
	/// with how much was left out, as the PC sends it.
	func writes(_ submission: String, as text: String, entry id: String, cut: Int? = nil) -> [String] {
		let (entry, taken) = state.withLock { state in
			state.taken.removeAll { $0.submission == submission }
			state.inConversation.insert(submission)
			let shown = cut.map { String(decoding: Array(text.utf16.prefix($0)), as: UTF16.self) } ?? text
			let left = cut.map { #","elided":\#(text.utf16.count - $0)"# } ?? ""
			let entry = #"{"type":"message","id":"\#(id)","message":{"role":"user","content":[{"type":"text","text":"\#(shown)"\#(left)}],"submission":"\#(submission)"}}"#
			state.whole[id] = #"{"type":"message","id":"\#(id)","message":{"role":"user","content":[{"type":"text","text":"\#(text)"}],"submission":"\#(submission)"}}"#
			state.entries.append(entry)
			return (entry, state.taken)
		}
		return [#"{"s":\#(pid),"f":{"type":"entry","entry":\#(entry)}}"#, status(taken)]
	}

	/// The user took it back at the terminal: it leaves what was taken without an entry.
	func takesBack(_ submission: String) -> [String] {
		let taken = state.withLock { state in
			state.taken.removeAll { $0.submission == submission }
			return state.taken
		}
		return [status(taken)]
	}

	private func status(_ taken: [(submission: String, text: String)]) -> String {
		#"{"s":\#(pid),"f":{"type":"status","status":{"taken":\#(list(taken)),"waiting":\#(line(taken))}}}"#
	}

	/// The line: what was taken and the agent has not begun on.
	private func line(_ taken: [(submission: String, text: String)]) -> String {
		let reading = state.withLock { $0.reading }
		let waiting = taken.filter { !reading.contains($0.submission) }
		return waiting.isEmpty ? "null" : "[" + waiting.map { #"{"text":"\#($0.text)","kind":"steering","submission":"\#($0.submission)"}"# }.joined(separator: ",") + "]"
	}

	private func list(_ taken: [(submission: String, text: String)]) -> String {
		"[" + taken.map { #"{"submission":"\#($0.submission)","text":"\#($0.text)"}"# }.joined(separator: ",") + "]"
	}
}

private let listed = #"{"t":"sessions","sessions":[{"pid":7,"sessionId":"a","project":"/a","status":"idle","since":1,"runningAgents":0,"controllable":true}]}"#

/// A message stays, on disk too, until an entry has its number, in whatever words: also when it is closed and opened
/// again before the session writes it down. One already in the conversation is not kept by its repeat.
@Test @MainActor func aNumberedMessageStaysUntilItsEntryComes() async throws {
	let pc = NumberedPC()
	let link = HandLink(first: [ready, listed]) { pc.respond($0) }
	let name = "test-\(UUID().uuidString)"
	let remote = computer(link, copy: name)
	await remote.start()
	try await until("the list") { remote.isCurrent }
	var session = remote.session(7)
	try await until("the follow") { session.isCurrent }

	session.send("fix it")
	try await until("it is taken") { session.outbox.first?.isTaken == true }
	let submission = try #require(pc.prompts.first?.submission)
	#expect(submission == session.outbox[0].submission && pc.taken == [submission])
	await LocalCopy(id: name).flush()
	#expect(LocalCopy(id: name).conversation("a")?.outbox.map(\.isTaken) == [true])

	// Closed and opened at once: it is still there, and waits for the agent.
	await remote.close(session)
	session = remote.session(7)
	try await until("the follow again") { session.isCurrent }
	#expect(session.outbox.map(\.isTaken) == [true] && pc.prompts.count == 1)

	// The PC writes it in other words, or shortened; its number tells.
	link.give(pc.writes(submission, as: "Fix it, and run the tests.", entry: "u1"))
	try await until("its entry") { session.outbox.isEmpty }
	#expect(session.entries.last?.id == "u1")

	// A repeat of one that is there already is answered as taken, and not listed: it is not kept.
	session.send("fix it")
	try await until("the second") { pc.prompts.count == 2 }
	let again = session.outbox[0].id
	link.give(pc.writes(pc.prompts[1].submission, as: "Fix it, and run the tests.", entry: "u2"))
	try await until("its entry") { session.outbox.isEmpty }
	_ = again

	// A command goes without a number, and is done with at its answer.
	session.send("/plan")
	try await until("the command") { pc.prompts.count == 3 && session.outbox.isEmpty }
	#expect(pc.prompts[2].submission.isEmpty)
	await remote.forget()
}

/// Gone from what the PC took without an entry, a message was taken back at the terminal: it says so, and goes again
/// only when the user says, under the same number.
@Test @MainActor func aMessageTakenBackAtTheTerminalWaitsForTheUser() async throws {
	let pc = NumberedPC()
	let link = HandLink(first: [ready, listed]) { pc.respond($0) }
	let remote = computer(link)
	await remote.start()
	try await until("the list") { remote.isCurrent }
	let session = remote.session(7)
	try await until("the follow") { session.isCurrent }

	session.send("look at the logs")
	try await until("it is taken") { session.outbox.first?.isTaken == true }
	let submission = session.outbox[0].submission
	link.give(pc.takesBack(submission))
	try await until("taken back") { session.outbox.first?.isTakenBack == true }
	#expect(session.outbox[0].problem == "Taken back at the terminal." && !session.isSending && pc.prompts.count == 1)

	session.retry(session.outbox[0].id)
	try await until("it goes again") { pc.prompts.count == 2 && session.outbox.first?.isTaken == true }
	#expect(pc.prompts[1].submission == submission)
	await remote.forget()
}

/// The connections of a test, one link each.
private final class Links: Sendable {
	private let list = Mutex<[HandLink]>([])
	func add(_ link: HandLink) { list.withLock { $0.append(link) } }
	func breakLast() { list.withLock { $0.last }?.close() }
}

/// After a break, a message neither taken nor in the conversation never arrived: it goes again by itself, under its
/// number, so the PC takes it once. One the PC lists is taken, and does not go again. A command has no number, and the
/// owner decides.
@Test @MainActor func afterABreakWhatNeverArrivedGoesAgain() async throws {
	let pc = NumberedPC()
	let links = Links()
	let remote = Remote(name: "test", copy: "test-\(UUID().uuidString)", connection: Connection(watching: []) {
		let link = HandLink(first: [ready, listed]) { pc.respond($0) }
		links.add(link)
		return link
	})
	await remote.start()
	try await until("the list") { remote.isCurrent }
	let session = remote.session(7)
	try await until("the follow") { session.isCurrent }

	// Lost on its way; then one taken whose answer is lost; and a command of another process.
	pc.loses(.message)
	session.send("two")
	try await until("two goes out") { pc.prompts.count == 1 }
	pc.loses(.nothing)
	links.breakLast()
	try await until("the follow after the break") { session.isCurrent && pc.prompts.count == 2 }
	let two = pc.prompts[0].submission
	#expect(pc.prompts[1].submission == two)

	pc.loses(.answer)
	session.send("three")
	try await until("three goes out") { pc.prompts.count == 3 }
	var command = Pending(text: "/compact now")
	command.sent = true
	session.outbox.append(command)
	pc.loses(.nothing)
	links.breakLast()
	try await until("the next follow") { session.isCurrent && session.outbox.first { $0.text == "three" }?.isTaken == true }
	try await until("the command is in doubt") { session.outbox.last?.problem == "It may have run already." }
	#expect(pc.prompts.filter { $0.text == "three" }.count == 1 && !pc.prompts.contains { $0.text == "/compact now" })
	await remote.forget()
}

/// In an older session the text decides: the agent's last answer of the turn before does not end a message just taken,
/// one text in the PC's line ends one message only, and a refusal is not hidden by a terminal's message like it.
@Test @MainActor func anOlderSessionGoesByTheText() async throws {
	let session = Session(pid: 7, sessionId: "a", connection: Connection(watching: []) { throw LinkError.disconnected }, copy: LocalCopy(id: "test-\(UUID().uuidString)"))
	func give(_ frame: String) throws { session.receive(try JSONDecoder().decode(Wire.RpcNotification.self, from: Data(frame.utf8))) }
	func user(_ id: String, _ text: String, pictures: Int = 0) -> String {
		let images = String(repeating: #",{"type":"image","data":"","mimeType":"image/jpeg"}"#, count: pictures)
		return #"{"type":"entry","entry":{"type":"message","id":"\#(id)","message":{"role":"user","content":[{"type":"text","text":"\#(text)"}\#(images)]}}}"#
	}
	func answer(_ id: String) -> String { #"{"type":"entry","entry":{"type":"message","id":"\#(id)","message":{"role":"assistant","content":[{"type":"text","text":"ok"}]}}}"# }
	func taken(_ text: String, pictures: Int = 0) -> Pending {
		var message = Pending(text: text, images: Array(repeating: Data([1]), count: pictures))
		(message.sent, message.isTaken) = (true, true)
		return message
	}
	try give(#"{"type":"snapshot","snapshot":{"entries":[],"reset":true,"hasMore":false,"status":{"sessionId":"a"}}}"#)

	// The end of the turn before comes after it was taken: it stays.
	session.outbox = [taken("/template go")]
	try give(answer("a0"))
	#expect(session.outbox.count == 1)
	// A user message in other words, then the answer: it is in there.
	try give(user("u1", "Go, and run the tests."))
	try give(answer("a1"))
	#expect(session.outbox.isEmpty)

	// Two of the same words, and the line shows one: one goes. A text that was in the line before tells of none.
	session.outbox = [taken("continue"), taken("continue")]
	try give(#"{"type":"status","status":{"steering":["continue"]}}"#)
	#expect(session.outbox.count == 1)
	try give(#"{"type":"status","status":{"steering":["continue"],"working":true}}"#)
	#expect(session.outbox.count == 1)

	// Pictures count: the same words with a picture are not this one without.
	session.outbox = [taken("see", pictures: 1)]
	try give(user("u2", "see"))
	#expect(session.outbox.count == 1)
	try give(user("u3", "see", pictures: 1))
	#expect(session.outbox.isEmpty)
}

/// What begins with "/" or asks for a skill anywhere goes without a number. A numbered message that an interrupt
/// reached first is answered as cancelled: taken back. A fork keeps what was taken, numbers and all.
@Test @MainActor func cancelledCommandsAndForks() async throws {
	let session = Session(pid: 7, sessionId: "a", connection: Connection(watching: []) { throw LinkError.disconnected }, copy: LocalCopy(id: "test-\(UUID().uuidString)"))
	func give(_ frame: String) throws { session.receive(try JSONDecoder().decode(Wire.RpcNotification.self, from: Data(frame.utf8))) }
	#expect(Pending(text: "/plan").isCommand && Pending(text: "use /skill:review on it").isCommand && !Pending(text: "a / b").isCommand)

	var taken = Pending(text: "keep going")
	(taken.sent, taken.isTaken) = (true, true)
	var waiting = Pending(text: "not sent yet")
	try give(#"{"type":"snapshot","snapshot":{"entries":[],"reset":true,"hasMore":false,"status":{"sessionId":"a","taken":[]}}}"#)
	session.outbox = [taken, waiting]
	try give(#"{"type":"status","status":{"taken":[{"submission":"\#(taken.submission)","text":"keep going"}]}}"#)
	#expect(session.outbox.first?.isListed == true)
	// The session goes on in a fork: the taken one goes along, the one not sent stays with its conversation.
	try give(#"{"type":"status","status":{"sessionId":"b"}}"#)
	#expect(session.sessionId == "b" && session.outbox.map(\.text) == ["keep going"] && session.outbox[0].isTaken)
	// A new conversation at the terminal leaves it out: taken back.
	try give(#"{"type":"status","status":{"sessionId":"c","taken":[]}}"#)
	#expect(session.outbox.first?.isTakenBack == true)
}

/// A change of a waiting message is on disk before it goes and stays until its outcome is known: here no answer comes,
/// and the message's entry comes in its old words, so the change did not take and is offered again.
@Test @MainActor func aChangeIsKeptUntilItsOutcomeIsKnown() async throws {
	let pc = NumberedPC()
	let link = HandLink(first: [ready, listed]) { data in
		let answer = pc.respond(data)
		guard let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let command = frame["f"] as? [String: Any],
			command["type"] as? String == "follow"
		else { return answer }
		return answer + [#"{"s":7,"f":{"type":"ready","supportsEditQueuedMessage":true}}"#]
	}
	let name = "test-\(UUID().uuidString)"
	let remote = computer(link, copy: name)
	await remote.start()
	try await until("the list") { remote.isCurrent }
	let session = remote.session(7)
	try await until("the follow and its ready") { session.isCurrent && session.canEditWaiting }
	await #expect(throws: LinkError.self) { _ = try await session.edit(UUID().uuidString, to: "not ours") }

	session.send("old words")
	try await until("it is taken") { session.outbox.first?.isTaken == true }
	let number = session.outbox[0].submission
	#expect(session.canEdit(number))
	// The agent has it already, and the answer that says so is lost.
	pc.reads(number)
	pc.holdsEditAnswers()
	let change = Task { try await session.edit(number, to: "new words") }
	try await until("the change on its way") { session.outbox.first?.editing?.text == "new words" }
	#expect(!session.canEdit(number))
	await LocalCopy(id: name).flush()
	#expect(LocalCopy(id: name).conversation("a")?.outbox.first?.editing?.text == "new words")

	link.give(pc.writes(number, as: "old words", entry: "u1"))
	try await until("its entry") { session.outbox.isEmpty }
	#expect(session.editsNotTaken.map(\.edit.text) == ["new words"] && session.editsNotTaken.first?.submission == number)
	await LocalCopy(id: name).flush()
	#expect(LocalCopy(id: name).conversation("a")?.editsNotTaken?.map(\.submission) == [number])
	await remote.forget()
	_ = await change.result
}

/// Take Back goes by the message's number (CONTRACT 3e): our message comes out of the line, and its words go back to the
/// message field, on disk until the view gave them. The status that drops it before the answer is not "taken back at the
/// terminal". One the agent has already stays, and its entry comes.
@Test @MainActor func aMessageTakenBackByItsNumberGoesBackToTheField() async throws {
	let pc = NumberedPC()
	let link = HandLink(first: [ready, listed]) { data in
		let answer = pc.respond(data)
		guard let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let command = frame["f"] as? [String: Any],
			command["type"] as? String == "follow"
		else { return answer }
		return answer + [#"{"s":7,"f":{"type":"ready","supportsRemoveWaitingMessage":true}}"#]
	}
	let name = "test-\(UUID().uuidString)"
	let remote = computer(link, copy: name)
	await remote.start()
	try await until("the list") { remote.isCurrent }
	let session = remote.session(7)
	try await until("the follow and its ready") { session.isCurrent && session.canRemoveWaiting }
	#expect(!session.canEditWaiting)
	await #expect(throws: LinkError.self) { _ = try await session.takeBack(UUID().uuidString) }

	session.send("take me back")
	try await until("it is taken") { session.outbox.first?.isTaken == true }
	let number = session.outbox[0].submission
	#expect(session.canTakeBack(number))
	let taking = Task { try await session.takeBack(number) }
	try await until("the status without it") { session.status.taken?.isEmpty == true }
	#expect(session.outbox.map(\.submission) == [number] && session.outbox.first?.asks == false && !session.canTakeBack(number))
	link.give(pc.removalAnswer())
	#expect(try await taking.value)
	#expect(session.outbox.isEmpty)
	#expect(session.editsNotTaken.map(\.edit.text) == ["take me back"] && session.editsNotTaken.first?.submission == number)
	#expect(session.editsNotTaken.first?.why == .takenBack)
	await LocalCopy(id: name).flush()
	#expect(LocalCopy(id: name).conversation("a")?.editsNotTaken?.map(\.submission) == [number])
	#expect(LocalCopy(id: name).conversation("a")?.outbox.isEmpty == true)
	session.forgetEditNotTaken(number)
	#expect(session.editsNotTaken.isEmpty)

	session.send("too late")
	try await until("it is taken") { session.outbox.first?.isTaken == true }
	let late = session.outbox[0].submission
	pc.reads(late)
	let lateTaking = Task { try await session.takeBack(late) }
	try await until("the removal asked") { !pc.removalAnswer().isEmpty && pc.removalAnswer()[0].contains("false") }
	link.give(pc.removalAnswer())
	#expect(try await lateTaking.value == false)
	#expect(session.outbox.map(\.submission) == [late] && session.canTakeBack(late) && session.editsNotTaken.isEmpty)
	link.give(pc.writes(late, as: "too late", entry: "u1"))
	try await until("its entry") { session.outbox.isEmpty }
	#expect(session.editsNotTaken.isEmpty)
	await remote.forget()
}

/// The agent took the message while it was being changed (CONTRACT 3e): the PC answers that nothing changed, the new
/// words go back to the message field once, also when its entry then comes in the old words, and nothing goes out again.
@Test @MainActor func aChangeTheAgentWasFasterThanComesBackOnce() async throws {
	let pc = NumberedPC()
	let link = HandLink(first: [ready, listed]) { data in
		let answer = pc.respond(data)
		guard let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let command = frame["f"] as? [String: Any],
			command["type"] as? String == "follow"
		else { return answer }
		return answer + [#"{"s":7,"f":{"type":"ready","supportsEditQueuedMessage":true,"supportsRemoveWaitingMessage":true}}"#]
	}
	let name = "test-\(UUID().uuidString)"
	let remote = computer(link, copy: name)
	await remote.start()
	try await until("the list") { remote.isCurrent }
	let session = remote.session(7)
	try await until("the follow and its ready") { session.isCurrent && session.canEditWaiting }
	// Three of ours with the same words: only the one asked for is meant, by its number.
	for _ in 0..<3 { session.send("same words") }
	try await until("all taken") { session.outbox.count == 3 && session.outbox.allSatisfy(\.isTaken) }
	let numbers = session.outbox.map(\.submission)
	pc.reads(numbers[1])
	#expect(try await session.edit(numbers[1], to: "new words") == false)
	#expect(session.editsNotTaken.map(\.submission) == [numbers[1]] && session.editsNotTaken.first?.edit.text == "new words")
	#expect(session.editsNotTaken.first?.why == .late)
	#expect(session.outbox.map(\.text) == ["same words", "same words", "same words"] && session.outbox.allSatisfy { $0.editing == nil })
	// The others can still be changed; the one being read has its entry come in the old words.
	#expect(try await session.edit(numbers[2], to: "third, changed"))
	link.give(pc.writes(numbers[1], as: "same words", entry: "u1"))
	try await until("its entry") { session.outbox.count == 2 }
	#expect(session.editsNotTaken.count == 1)
	#expect(session.outbox.map(\.text) == ["same words", "third, changed"])
	// Given back once: gone, also on disk; nothing went out again.
	session.forgetEditNotTaken(numbers[1])
	await LocalCopy(id: name).flush()
	#expect(LocalCopy(id: name).conversation("a")?.editsNotTaken?.isEmpty == true)
	#expect(pc.prompts.count == 3 && Set(pc.prompts.map(\.submission)) == Set(numbers))
	await remote.forget()
}

@MainActor private func numberedSession(_ pc: NumberedPC) async throws -> (Remote, Session, HandLink, String) {
	let link = HandLink(first: [ready, listed]) { data in
		let answer = pc.respond(data)
		guard let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let command = frame["f"] as? [String: Any],
			command["type"] as? String == "follow"
		else { return answer }
		return answer + [#"{"s":7,"f":{"type":"ready","supportsEditQueuedMessage":true,"supportsRemoveWaitingMessage":true}}"#]
	}
	let name = "test-\(UUID().uuidString)"
	let remote = computer(link, copy: name)
	await remote.start()
	try await until("the list") { remote.isCurrent }
	let session = remote.session(7)
	try await until("the follow and its ready") { session.isCurrent && session.canEditWaiting }
	return (remote, session, link, name)
}

/// A change whose answer is lost, of a message then taken back at the terminal: the bubble shows the new words, and Send
/// Again sends those; the answer that comes after settles nothing again.
@Test @MainActor func aChangedMessageTakenBackAtTheTerminalGoesAgainAsShown() async throws {
	let pc = NumberedPC()
	let (remote, session, link, _) = try await numberedSession(pc)
	session.send("old words")
	try await until("it is taken") { session.outbox.first?.isTaken == true }
	let number = session.outbox[0].submission
	pc.holdsEditAnswers()
	let change = Task { try await session.edit(number, to: "new words") }
	try await until("the change asked") { !pc.editAnswer().isEmpty }
	link.give(pc.takesBack(number))
	try await until("taken back") { session.outbox.first?.isTakenBack == true }
	#expect(session.outbox.first?.text == "new words" && session.outbox.first?.editing == nil && session.editsNotTaken.isEmpty)
	session.retry(session.outbox[0].id)
	try await until("sent again") { pc.prompts.count == 2 }
	#expect(pc.prompts.last?.text == "new words" && pc.prompts.last?.submission == number)
	link.give(pc.editAnswer())
	_ = await change.result
	#expect(session.outbox.first?.text == "new words" && session.editsNotTaken.isEmpty)
	await remote.forget()
}

/// The entry tells first that a change did not take, and the view gives the words back; the answer that comes after
/// does not give them again.
@Test @MainActor func aChangeIsSettledOnce() async throws {
	let pc = NumberedPC()
	let (remote, session, link, _) = try await numberedSession(pc)
	session.send("old words")
	try await until("it is taken") { session.outbox.first?.isTaken == true }
	let number = session.outbox[0].submission
	pc.reads(number)
	pc.holdsEditAnswers()
	let change = Task { try await session.edit(number, to: "new words") }
	try await until("the change asked") { !pc.editAnswer().isEmpty }
	link.give(pc.writes(number, as: "old words", entry: "u1"))
	try await until("its entry") { session.outbox.isEmpty }
	#expect(session.editsNotTaken.map(\.submission) == [number])
	session.forgetEditNotTaken(number)
	link.give(pc.editAnswer())
	#expect(try await change.value == false)
	#expect(session.editsNotTaken.isEmpty)
	await remote.forget()
}

/// A long message comes into the conversation cut, as the PC sends it: its start and how much was left out. A change
/// that took is not taken for one that did not.
@Test @MainActor func aLongChangeThatTookIsNotGivenBack() async throws {
	let pc = NumberedPC()
	let (remote, session, link, _) = try await numberedSession(pc)
	session.send("old words")
	try await until("it is taken") { session.outbox.first?.isTaken == true }
	let number = session.outbox[0].submission
	let long = String(repeating: "new words, many of them ", count: 40)
	pc.holdsEditAnswers()
	let change = Task { try await session.edit(number, to: long) }
	try await until("the change asked") { !pc.editAnswer().isEmpty }
	link.give(pc.writes(number, as: long, entry: "u1", cut: 100))
	try await until("its entry") { session.outbox.isEmpty }
	#expect(session.editsNotTaken.isEmpty)
	link.give(pc.editAnswer())
	#expect(try await change.value)
	#expect(session.editsNotTaken.isEmpty)
	await remote.forget()
}

/// A long message whose change alters only its last letter comes in cut, where old and new words look the same: the
/// entry tells nothing, and the change is kept until its answer tells (here: the agent had it).
@Test @MainActor func aCutEntryThatCannotTellLeavesTheChangeToItsAnswer() async throws {
	let pc = NumberedPC()
	let (remote, session, link, name) = try await numberedSession(pc)
	let old = String(repeating: "words of a long message ", count: 20) + "A"
	session.send(old)
	try await until("it is taken") { session.outbox.first?.isTaken == true }
	let number = session.outbox[0].submission
	pc.reads(number)
	pc.holdsEditAnswers()
	let new = String(old.dropLast()) + "B"
	let change = Task { try await session.edit(number, to: new) }
	try await until("the change asked") { !pc.editAnswer().isEmpty }
	// The PC gives no whole entry: only the answer can tell.
	pc.withholdsWhole()
	link.give(pc.writes(number, as: old, entry: "u1", cut: 100))
	try await until("its entry") { session.outbox.isEmpty }
	try await Task.sleep(for: .milliseconds(200))
	#expect(session.editsNotTaken.isEmpty)
	// Written down together: the message gone, its change open.
	await LocalCopy(id: name).flush()
	let kept = LocalCopy(id: name).conversation("a")
	#expect(kept?.outbox.isEmpty == true && kept?.editsUnsettled?.map(\.edit.text) == [new])
	link.give(pc.editAnswer())
	#expect(try await change.value == false)
	#expect(session.editsNotTaken.map(\.edit.text) == [new])
	await remote.forget()
}

/// The same, with the answer lost: the whole entry tells.
@Test @MainActor func aCutEntryThatCannotTellIsAskedForWhole() async throws {
	let pc = NumberedPC()
	let (remote, session, link, _) = try await numberedSession(pc)
	let old = String(repeating: "words of a long message ", count: 20) + "A"
	session.send(old)
	try await until("it is taken") { session.outbox.first?.isTaken == true }
	let number = session.outbox[0].submission
	pc.reads(number)
	pc.holdsEditAnswers()
	let change = Task { try await session.edit(number, to: String(old.dropLast()) + "B") }
	try await until("the change asked") { !pc.editAnswer().isEmpty }
	link.give(pc.writes(number, as: old, entry: "u1", cut: 100))
	try await until("the whole entry told") { session.editsNotTaken.count == 1 }
	#expect(session.editsNotTaken.first?.edit.text.hasSuffix("B") == true)
	await remote.forget()
	_ = await change.result
}

/// After Send Again under the same number, a newer change is open: the first change's late answer does not settle it.
@Test @MainActor func aLateAnswerSettlesItsOwnChangeOnly() async throws {
	let pc = NumberedPC()
	let (remote, session, link, _) = try await numberedSession(pc)
	session.send("old words")
	try await until("it is taken") { session.outbox.first?.isTaken == true }
	let number = session.outbox[0].submission
	pc.holdsEditAnswers()
	let first = Task { try await session.edit(number, to: "first change") }
	try await until("the first change asked") { pc.editAnswers.count == 1 }
	link.give(pc.takesBack(number))
	try await until("taken back") { session.outbox.first?.isTakenBack == true }
	session.retry(session.outbox[0].id)
	try await until("taken again") { session.outbox.first?.isTaken == true }
	let second = Task { try await session.edit(number, to: "second change") }
	try await until("the second change asked") { pc.editAnswers.count == 2 }
	link.give([pc.editAnswers[0]])
	_ = await first.result
	#expect(session.outbox.first?.editing?.text == "second change")
	link.give([pc.editAnswers[1]])
	#expect(try await second.value)
	#expect(session.outbox.first?.text == "second change" && session.outbox.first?.editing == nil && session.editsNotTaken.isEmpty)
	await remote.forget()
}

/// A change whose outcome is still open when the app ends is asked for again once the session answers a follow after
/// the restart, also one that brings nothing new.
@Test @MainActor func anOpenChangeIsAskedForAfterARestart() async throws {
	let pc = NumberedPC()
	let (remote, session, link, name) = try await numberedSession(pc)
	let old = String(repeating: "words of a long message ", count: 20) + "A"
	session.send(old)
	try await until("it is taken") { session.outbox.first?.isTaken == true }
	let number = session.outbox[0].submission
	pc.reads(number)
	pc.holdsEditAnswers()
	pc.withholdsWhole()
	let change = Task { try await session.edit(number, to: String(old.dropLast()) + "B") }
	try await until("the change asked") { !pc.editAnswer().isEmpty }
	link.give(pc.writes(number, as: old, entry: "u1", cut: 100))
	try await until("its entry") { session.outbox.isEmpty }
	await remote.save()
	await remote.stop()
	_ = await change.result

	// The next start: the PC gives whole entries again.
	let again = NumberedPC()
	again.adopt(pc)
	let link2 = HandLink(first: [ready, listed]) { data in
		let answer = again.respond(data)
		guard let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let command = frame["f"] as? [String: Any],
			command["type"] as? String == "follow"
		else { return answer }
		return answer + [#"{"s":7,"f":{"type":"ready","supportsEditQueuedMessage":true}}"#]
	}
	let restarted = computer(link2, copy: name)
	await restarted.start()
	try await until("the list") { restarted.isCurrent }
	let reopened = restarted.session(7)
	try await until("the open change told by the whole entry") { reopened.editsNotTaken.count == 1 }
	#expect(reopened.editsNotTaken.first?.edit.text.hasSuffix("B") == true)
	await restarted.forget()
}
