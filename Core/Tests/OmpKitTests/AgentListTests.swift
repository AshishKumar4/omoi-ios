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

private func agent(_ id: String, _ status: String = "running") -> String { #"{"id":"\#(id)","name":"task","status":"\#(status)"}"# }

/// A PC whose follow answer says `agentChanges` tells in a status only the agents that changed or came, and the ids of
/// those that left; one without it tells them whole each time. Either way the list is the PC's.
@Test @MainActor func theAgentsAreThePCsWithOrWithoutEarly() throws {
	let pc = PairedPC(endpoint: Endpoint(host: "a", port: 1, fingerprint: ""), device: "test-\(UUID().uuidString)", name: "a")
	let copy = LocalCopy(of: pc)
	defer { copy.remove() }
	let ids = { (session: Session) in (session.status.agents ?? []).map(\.id) }

	let early = Session(pid: 1, sessionId: "a", connection: Connection(to: pc, key: Key()), copy: copy)
	try tell(early, #"{"type":"snapshot","snapshot":{"entries":[],"reset":true,"hasMore":false,"agentChanges":true,"status":{"sessionId":"a","asking":true,"agents":[\#(agent("A")),\#(agent("B")),\#(agent("C"))]}}}"#)
	try tell(early, #"{"type":"snapshot","snapshot":{"entries":[],"reset":false,"hasMore":false,"agentChanges":true,"status":{"sessionId":"a","agents":[\#(agent("A")),\#(agent("B")),\#(agent("C"))]}}}"#)
	try tell(early, #"{"type":"status","status":{"agents":[\#(agent("B", "completed")),\#(agent("D"))],"agentsGone":["C"]}}"#)
	#expect(ids(early) == ["A", "B", "D"])
	#expect(early.status.agents?.first { $0.id == "B" }?.status == .completed)
	try tell(early, #"{"type":"status","status":{"working":true}}"#)
	#expect(ids(early) == ["A", "B", "D"] && early.status.working == true)
	// A snapshot tells them whole again.
	try tell(early, #"{"type":"snapshot","snapshot":{"entries":[],"reset":false,"hasMore":false,"agentChanges":true,"status":{"sessionId":"a","agents":[\#(agent("D"))]}}}"#)
	#expect(ids(early) == ["D"])
	// A follow answered from the file has no `asking` to go by: the flag says it all the same.
	let fromFile = Session(pid: 3, sessionId: "c", connection: Connection(to: pc, key: Key()), copy: copy)
	try tell(fromFile, #"{"type":"snapshot","snapshot":{"entries":[],"reset":true,"hasMore":false,"agentChanges":true,"status":{"sessionId":"c","agents":[\#(agent("A")),\#(agent("B"))]}}}"#)
	try tell(fromFile, #"{"type":"status","status":{"agentsGone":["A"]}}"#)
	#expect(ids(fromFile) == ["B"])

	let older = Session(pid: 2, sessionId: "b", connection: Connection(to: pc, key: Key()), copy: copy)
	try tell(older, #"{"type":"snapshot","snapshot":{"entries":[],"reset":true,"hasMore":false,"status":{"sessionId":"b","agents":[\#(agent("A")),\#(agent("B"))]}}}"#)
	try tell(older, #"{"type":"status","status":{"agents":[\#(agent("B", "completed"))]}}"#)
	#expect(ids(older) == ["B"])
}
