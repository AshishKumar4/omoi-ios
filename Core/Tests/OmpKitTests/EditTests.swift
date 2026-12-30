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

/// Editing a waiting message is offered only where the session's own `ready` says it takes it: not before, not where it
/// leaves it out, as `omp --mode rpc` and older sessions do.
@Test @MainActor func editingIsOfferedWhereTheSessionSaysSo() throws {
	let pc = PairedPC(endpoint: Endpoint(host: "a", port: 1, fingerprint: ""), device: "test-\(UUID().uuidString)", name: "a")
	let copy = LocalCopy(of: pc)
	defer { copy.remove() }
	let tell = { (session: Session, frame: String) in session.receive(try JSONDecoder().decode(Wire.RpcNotification.self, from: Data(frame.utf8))) }
	let terminal = Session(pid: 1, sessionId: "a", connection: Connection(to: pc, key: Key()), copy: copy)
	#expect(!terminal.canEditWaiting)
	try tell(terminal, #"{"type":"ready","protocolVersion":1,"supportsBashExcludeFromContext":true,"supportsEditQueuedMessage":true}"#)
	#expect(terminal.canEditWaiting)
	// Only our own messages: the others' are known by a label.
	terminal.send("ours")
	let ours = try #require(terminal.outbox.first).submission
	// Only while it stands in the PC's line: one the agent has is out of it.
	#expect(!terminal.canEdit(ours))
	try tell(terminal, #"{"type":"status","status":{"waiting":[{"text":"ours","kind":"steering","submission":"\#(ours)"}]}}"#)
	#expect(terminal.canEdit(ours) && !terminal.canEdit(UUID().uuidString))
	try tell(terminal, #"{"type":"status","status":{"waiting":null}}"#)
	#expect(!terminal.canEdit(ours))
	let rpc = Session(pid: 2, sessionId: "b", connection: Connection(to: pc, key: Key()), copy: copy)
	try tell(rpc, #"{"type":"ready","protocolVersion":1,"supportsBashExcludeFromContext":true}"#)
	#expect(!rpc.canEditWaiting)
}
