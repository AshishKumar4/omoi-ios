import CryptoKit
import Foundation
import OmpRpc
import Testing

@testable import OmpKit

/// Against a real `omp remote` and a real session with a scripted model; `scripts/live-test.sh` provides both.
private let link = ProcessInfo.processInfo.environment["OMP_LINK"]

private struct TestKey: DeviceKey {
	let key = P256.Signing.PrivateKey()
	var publicKey: Data { key.publicKey.x963Representation }
	func sign(_ message: Data) throws -> Data { try key.signature(for: message).rawRepresentation }
}

@MainActor private func wait(_ what: String, seconds: Double = 15, for condition: () -> Bool) async throws {
	let end = Date.now.addingTimeInterval(seconds)
	while !condition() {
		guard Date.now < end else { throw LinkError.refused("Timed out waiting for \(what)") }
		try await Task.sleep(for: .milliseconds(5))
	}
}

@Test(.enabled(if: link != nil)) @MainActor func pairsAndFollowsASession() async throws {
	let code = try #require(PairingCode(link!))
	let key = TestKey()

	// Another certificate at the same address is refused before anything is sent.
	var forged = code.fingerprint
	forged.replaceSubrange(forged.startIndex...forged.startIndex, with: forged.hasPrefix("A") ? "B" : "A")
	let impostor = try #require(PairingCode(link!.replacing(code.fingerprint, with: forged)))
	await #expect(throws: (any Error).self) { try await pair(impostor, as: "Test", key: key) { _ in } }

	let pc = try await pair(code, as: "Swift test", key: key) { step in
		if case .compare(let digits) = step { print("PHONE CODE \(digits)") }
	}
	let remote = Remote(pc, key: key)
	await remote.start()
	try await wait("the session list") { remote.isCurrent && !remote.sessions.isEmpty }
	let pid = try #require(remote.sessions.first { $0.controllable }).pid

	let session = remote.session(pid)
	try await wait("the session") { session.isCurrent }
	#expect(session.status.model?.id == "fake")

	// The preview of a reply is the message that is then saved.
	var preview = ""
	_ = try await session.run(Wire.Command.Prompt(message: "hello from swift"))
	try await wait("the reply") {
		if let text = session.reply?.blocks.last(where: { $0.kind == .text })?.text, !text.isEmpty { preview = text }
		return session.entries.last?.message?.role == "assistant" && session.status.working == false
	}
	let saved = try #require(session.entries.last)
	#expect(session.entries.dropLast().last?.text == "hello from swift")
	#expect(!preview.isEmpty && saved.text.hasPrefix(preview))
	#expect(session.reply == nil)

	// The compact form of an entry has a whole one behind it.
	session.send("demo")
	try await wait("the tools", seconds: 30) { session.status.working == false && session.entries.last?.text.contains("one shared pool") == true }
	let result = try #require(session.entries.first { $0.message?.toolName == "bash" })
	#expect(try await session.whole(result.id).text.contains("checked"))

	// After a lost connection nothing is missing and nothing is there twice.
	await remote.stop()
	try await wait("the loss") { !session.isCurrent }
	let before = session.entries
	session.send("written offline")
	#expect(session.outbox.count == 1)
	await remote.start()
	try await wait("the session again") { session.isCurrent && remote.isCurrent }
	#expect(Array(session.entries.prefix(before.count)) == before)
	try await wait("the message written offline") { session.outbox.isEmpty && session.entries.contains { $0.text == "written offline" } }
	try await wait("its reply") { session.status.working == false && session.entries.last?.message?.role == "assistant" }
	#expect(session.entries.count { $0.text == "written offline" } == 1)
	#expect(Set(session.entries.map(\.id)).count == session.entries.count)

	// Resumed in another process, it goes on where it was, without being opened again.
	let (first, entries) = (session.pid, session.entries)
	session.send("restart yourself")
	try await wait("the other process", seconds: 40) { session.pid != first && session.isCurrent }
	#expect(remote.session(first) === session && !session.hasEnded)
	#expect(Array(session.entries.prefix(entries.count)) == entries)
	session.send("after the restart")
	try await wait("its reply there", seconds: 20) { session.status.working == false && session.entries.last?.text.contains("after the restart") == true && session.entries.last?.message?.role == "assistant" }
	#expect(Set(session.entries.map(\.id)).count == session.entries.count)

	// What the phone kept opens the session full, before any connection.
	await remote.stop()
	try await Task.sleep(for: .milliseconds(500))
	let kept = Remote(pc, key: key)
	let again = kept.session(session.pid)
	#expect(again.entries.last?.id == session.entries.last?.id)
	await kept.forget()
	#expect(Remote(pc, key: key).sessions.isEmpty)

	// An unknown phone is told so, and does not keep trying.
	let stranger = Remote(PairedPC(endpoint: pc.endpoint, device: UUID().uuidString, name: "x"), key: TestKey())
	await stranger.start()
	try await wait("the refusal") { if case .refused = stranger.state { true } else { false } }
	#expect(stranger.sessions.isEmpty)
	await remote.stop()
}
