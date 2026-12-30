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

@MainActor private func tell(_ session: Session, _ frame: String) throws {
	session.receive(try JSONDecoder().decode(Wire.RpcNotification.self, from: Data(frame.utf8)))
}

private func said(_ id: String) -> String { #"{"type":"message","id":"\#(id)","message":{"role":"assistant","content":[{"type":"text","text":"\#(id)"}]}}"# }

private func snapshot(_ conversation: String, entries: [String] = [], reset: Bool = false, hasMore: Bool = false, asking: Bool = false, taken: [String]? = nil) -> String {
	let list = taken.map { #","taken":[\#($0.map { #"{"submission":"\#($0)","text":"x"}"# }.joined(separator: ","))]"# } ?? ""
	return #"{"type":"snapshot","snapshot":{"entries":[\#(entries.map(said).joined(separator: ","))],"reset":\#(reset),"hasMore":\#(hasMore),"status":{"sessionId":"\#(conversation)"\#(asking ? #","asking":true"# : "")\#(list)}}}"#
}

@MainActor private func session(_ conversation: String) -> (Session, LocalCopy) {
	let pc = PairedPC(endpoint: Endpoint(host: "a", port: 1, fingerprint: ""), device: "test-\(UUID().uuidString)", name: "a")
	let copy = LocalCopy(of: pc)
	return (Session(pid: 1, sessionId: conversation, connection: Connection(to: pc, key: Key()), copy: copy), copy)
}

/// While the PC asks the session (an early follow), what comes from the file is shown and nothing else: a fork it tells of
/// does not take our taken message away, and nothing of it is on disk; the session's own snapshot decides, once.
@Test @MainActor func whileThePCAsksWhatComesIsOnlyShown() throws {
	let (one, copy) = session("a")
	defer { copy.remove() }
	try tell(one, snapshot("a", entries: ["e1"], reset: true, taken: []))
	one.send("waits in line")
	let number = try #require(one.outbox.first).submission
	try tell(one, #"{"type":"status","status":{"taken":[{"submission":"\#(number)","text":"waits in line"}]}}"#)
	#expect(one.outbox.first?.isTaken == true)

	// The file's page tells of a fork and of a newer entry: kept unseen; the known copy shows.
	try tell(one, snapshot("b", entries: ["e1", "e2"], reset: true, asking: true))
	#expect(one.entries.map(\.id) == ["e1"] && one.sessionId == "a")
	#expect(one.outbox.map(\.submission) == [number] && one.outbox.first?.isTaken == true)
	#expect(copy.conversation("a")?.entries.map(\.id) == ["e1"] && copy.conversation("b") == nil)

	// Meanwhile the file tells more, and a status from it names the fork and a line without our message: kept unseen,
	// and nothing concluded; the title and state show.
	try tell(one, #"{"type":"entry","entry":\#(said("e2b"))}"#)
	try tell(one, #"{"type":"status","status":{"sessionId":"b","title":"From the file","asking":true,"taken":[]}}"#)
	#expect(one.entries.map(\.id) == ["e1"] && one.sessionId == "a" && one.status.title == "From the file")
	#expect(one.outbox.map(\.submission) == [number] && one.outbox.first?.isTaken == true && one.outbox.first?.isTakenBack == false)

	// The session's own snapshot, an increment on that page: read together with it, once. The fork keeps the line,
	// number and all, and A's copy keeps only A's entries.
	try tell(one, snapshot("b", entries: ["e3"], taken: [number]))
	#expect(one.entries.map(\.id) == ["e1", "e2", "e2b", "e3"] && one.sessionId == "b")
	#expect(one.outbox.map(\.submission) == [number] && one.outbox.first?.isTaken == true)
	#expect(copy.conversation("a")?.entries.map(\.id) == ["e1"])
	#expect(copy.conversation("b")?.entries.map(\.id) == ["e1", "e2", "e2b", "e3"])
}

/// A break whose history is not read yet holds back only what went out before it: a message sent after it, and taken
/// back at the terminal, is told as taken back at once.
@Test @MainActor func aGapHoldsBackOnlyWhatWentOutBeforeIt() throws {
	let (one, copy) = session("a")
	defer { copy.remove() }
	try tell(one, snapshot("a", entries: ["e1"], reset: true, taken: []))
	// After a break, only the newest page: e1 is not on it, and nothing was on its way.
	try tell(one, snapshot("a", entries: ["e9"], reset: true, hasMore: true, taken: []))
	one.send("after the break")
	let number = try #require(one.outbox.first).submission
	try tell(one, #"{"type":"status","status":{"taken":[{"submission":"\#(number)","text":"after the break"}]}}"#)
	try tell(one, #"{"type":"status","status":{"taken":[]}}"#)
	#expect(one.outbox.first?.isTakenBack == true)
}
