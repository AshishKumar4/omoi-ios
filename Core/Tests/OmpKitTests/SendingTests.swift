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

/// What the PC answers after a break: what came since, or its newest page when it cannot tell.
@MainActor private func answer(_ session: Session, in conversation: String, came texts: [String] = [], isAll: Bool = true) throws {
	let entries = texts.map { #"{"type":"message","id":"\#(UUID().uuidString)","message":{"role":"user","content":[{"type":"text","text":"\#($0)"}]}}"# }
	let frame = #"{"type":"snapshot","snapshot":{"entries":[\#(entries.joined(separator: ","))],"reset":\#(!isAll),"hasMore":false,"status":{"sessionId":"\#(conversation)"}}}"#
	session.receive(try JSONDecoder().decode(Wire.RpcNotification.self, from: Data(frame.utf8)))
}

/// The PC is never reached here, so each message goes out and its answer is lost, as when a connection breaks.
@Test @MainActor func aMessageIsNeitherLostNorSentTwiceUnasked() async throws {
	let pc = PairedPC(endpoint: Endpoint(host: "a", port: 1, fingerprint: ""), device: "test-\(UUID().uuidString)", name: "a")
	let copy = LocalCopy(of: pc)
	defer { copy.remove() }
	let session = Session(pid: 1, sessionId: "a", connection: Connection(to: pc, key: Key()), copy: copy)
	func breaks(sending text: String, images: [Data] = []) async throws {
		session.send(text, images: images)
		while session.outbox.last?.sent != true { try await Task.sleep(for: .milliseconds(5)) }
		await copy.flush()
		try await Task.sleep(for: .milliseconds(50))
		session.lostConnection()
	}
	try answer(session, in: "a")

	// It arrived; or it did not, and goes out again by itself.
	try await breaks(sending: "one")
	try answer(session, in: "a", came: ["one"])
	#expect(session.outbox.isEmpty)
	try await breaks(sending: "two")
	try answer(session, in: "a", came: ["something else"])
	#expect(session.outbox.map(\.text) == ["two"] && session.outbox[0].problem == nil)
	session.discard(session.outbox[0].id)

	// The start alone does not make it the same message, and where nothing is certain the owner is asked.
	let quote = String(repeating: "> the same code ", count: 100)
	try await breaks(sending: quote + "second")
	try answer(session, in: "a", came: [quote + "first"], isAll: false)
	#expect(session.outbox.count == 1 && session.outbox[0].problem != nil)
	session.discard(session.outbox[0].id)
	for (text, images) in [("/plan", []), ("", [Data([1])])] {
		try await breaks(sending: text, images: images)
		try answer(session, in: "a")
		#expect(session.outbox.count == 1 && session.outbox[0].problem != nil)
		session.discard(session.outbox[0].id)
	}

	// A fork goes on from the same entries, and does not get what was written for the first conversation.
	session.lostConnection()
	session.send("for a")
	try answer(session, in: "b")
	#expect(session.outbox.isEmpty && session.sessionId == "b")
	#expect(copy.conversation("a")?.outbox.map(\.text) == ["for a"])
	try answer(session, in: "a", isAll: false)
	#expect(session.outbox.map(\.text) == ["for a"])
}
