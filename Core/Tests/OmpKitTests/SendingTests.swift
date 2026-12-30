import CryptoKit
import Foundation
import OmpRpc
import Testing

@testable import OmpKit

private struct Key: DeviceKey {
	let key = P256.Signing.PrivateKey()
	var publicKey: Data { key.publicKey.x963Representation }
	func sign(_ message: Data) throws -> Data { try key.signature(for: message).rawRepresentation }
}

/// What the PC answers after a break: what came since, or its newest page when it cannot tell. Asking: from the session's
/// file, while the session itself is asked (an early follow).
@MainActor private func answer(_ session: Session, in conversation: String, came texts: [String] = [], left: Int = 0, isAll: Bool = true, asking: Bool = false) throws {
	let entries = texts.map { #"{"type":"message","id":"\#(UUID().uuidString)","message":{"role":"user","content":[{"type":"text","text":"\#($0)","elided":\#(left)}]}}"# }
	let frame = #"{"type":"snapshot","snapshot":{"entries":[\#(entries.joined(separator: ","))],"reset":\#(!isAll),"hasMore":false,"status":{"sessionId":"\#(conversation)"\#(asking ? #","asking":true"# : "")}}}"#
	session.receive(try JSONDecoder().decode(Wire.RpcNotification.self, from: Data(frame.utf8)))
}

/// The PC is never reached here, so each message goes out and its answer is lost, as when a connection breaks.
@Test @MainActor func aMessageIsNeitherLostNorSentTwiceUnasked() async throws {
	let pc = PairedPC(endpoint: Endpoint(host: "a", port: 1, fingerprint: ""), device: "test-\(UUID().uuidString)", name: "a")
	let copy = LocalCopy(of: pc)
	defer { copy.remove() }
	let session = Session(pid: 1, sessionId: "a", connection: Connection(to: pc, key: Key()), copy: copy)
	func isSent() async throws {
		let end = Date.now.addingTimeInterval(30)
		while session.outbox.last?.sent != true {
			try #require(Date.now < end, "it goes out")
			await Task.yield()
		}
	}
	/// The try to send has failed.
	func isOver() async throws {
		let end = Date.now.addingTimeInterval(30)
		while session.inFlight != nil {
			try #require(Date.now < end, "the try ends")
			await Task.yield()
		}
	}
	func breaks(sending text: String, images: [Data] = []) async throws {
		session.send(text, images: images)
		try await isSent()
		try await isOver()
		session.lostConnection()
	}
	try answer(session, in: "a")

	// The PC tells all of it again while a message is on its way, and no connection was lost.
	for number in 0..<200 { copy.save(LocalCopy.Conversation(entries: [], hasMore: false, outbox: []), of: "busy-\(number)") }
	session.send("on its way")
	try await isSent()
	try answer(session, in: "a", isAll: false)
	try #require(session.outbox[0].sent && session.outbox[0].problem == nil)
	try await isOver()
	session.discard(session.outbox[0].id)

	// It arrived; or nothing tells, since this PC may have taken it and write it down later: the owner decides.
	try await breaks(sending: "one")
	try answer(session, in: "a", came: ["one"])
	try #require(session.outbox.isEmpty)
	try await breaks(sending: "two")
	try answer(session, in: "a", came: ["something else"])
	try #require(session.outbox.map(\.text) == ["two"] && session.outbox[0].problem != nil && !session.outbox[0].sent)
	session.discard(session.outbox[0].id)

	// The PC answers from the file while it asks the session: nothing is concluded until the session answers itself. Found
	// in that page, it arrived; found nowhere, the owner decides, as above, but only then.
	try await breaks(sending: "three")
	try answer(session, in: "a", came: ["three"], asking: true)
	try #require(session.isAsking && session.outbox.map(\.text) == ["three"] && session.outbox[0].sent && session.outbox[0].problem == nil)
	try answer(session, in: "a")
	try #require(!session.isAsking && session.outbox.isEmpty)
	try await breaks(sending: "four")
	try answer(session, in: "a", asking: true)
	try #require(session.outbox.map(\.text) == ["four"] && session.outbox[0].sent && session.outbox[0].problem == nil)
	try answer(session, in: "a")
	try #require(session.outbox.map(\.text) == ["four"] && session.outbox[0].problem != nil && !session.outbox[0].sent)
	session.discard(session.outbox[0].id)

	// The start alone does not make it the same message, and where nothing is certain the owner is asked.
	let quote = String(repeating: "> the same code ", count: 100)
	try await breaks(sending: quote + "second")
	try answer(session, in: "a", came: [quote + "first"], isAll: false)
	try #require(session.outbox.count == 1 && session.outbox[0].problem != nil)
	session.discard(session.outbox[0].id)
	// The PC shortens a very long one, and says by how much.
	try await breaks(sending: quote + "second")
	try answer(session, in: "a", came: [quote], left: "another".utf16.count)
	try #require(session.outbox.count == 1)
	session.discard(session.outbox[0].id)
	for (end, kept) in [("second", ""), ("\u{2764}\u{FE0F}", "\u{2764}")] {
		try await breaks(sending: quote + end)
		try answer(session, in: "a", came: [quote + kept], left: end.utf16.count - kept.utf16.count)
		try #require(session.outbox.isEmpty)
	}
	for (text, images) in [("/plan", []), ("", [Data([1])])] {
		try await breaks(sending: text, images: images)
		try answer(session, in: "a")
		try #require(session.outbox.count == 1 && session.outbox[0].problem != nil)
		session.discard(session.outbox[0].id)
	}

	// A fork goes on from the same entries, and does not get what was written for the first conversation.
	session.lostConnection()
	session.send("for a")
	try answer(session, in: "b")
	try #require(session.outbox.isEmpty && session.sessionId == "b")
	#expect(copy.conversation("a")?.outbox.map(\.text) == ["for a"])
	try answer(session, in: "a", isAll: false)
	try #require(session.outbox.map(\.text) == ["for a"])

	// A copy that cannot be read while the phone is locked is not replaced, and comes first once it can be.
	var locked = Pending(text: "before the lock")
	locked.sent = true
	copy.save(LocalCopy.Conversation(entries: [], hasMore: false, outbox: [locked]), of: "c")
	await copy.flush()
	let file = copy.file(of: "c").path
	try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file)
	try answer(session, in: "c", isAll: false)
	session.lostConnection()
	session.send("while locked")
	await copy.flush()
	try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file)
	#expect(copy.conversation("c")?.outbox.map(\.text) == ["before the lock"])
	session.openClosedCopy()
	try #require(session.outbox.map(\.text) == ["before the lock", "while locked"])
	// What came of the one sent before, the next follow tells; this PC cannot, so the owner decides.
	try #require(session.outbox[0].sent && session.outbox[0].problem == nil)
	try answer(session, in: "c", isAll: false)
	try #require(session.outbox[0].problem != nil && session.outbox[1].problem == nil)
	#expect(copy.conversation("c")?.outbox.count == 2)
}
