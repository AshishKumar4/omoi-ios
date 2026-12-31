import CryptoKit
import Foundation
import Network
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

/// A SOCKS proxy, as Tailscale's in the app: it passes connections on to the PC, until it takes nothing from the phone
/// any more. Through a proxy URLSession behaves in its own way when a connection ends.
private final class Valve: @unchecked Sendable {
	private let listener: NWListener
	private let queue = DispatchQueue(label: "valve")
	private let pc: NWEndpoint
	private var links: [Link] = []
	private var closed = 0

	private final class Link { var isClosed = false }

	init(to endpoint: Endpoint) async throws {
		pc = .hostPort(host: .init(endpoint.host), port: .init(rawValue: UInt16(endpoint.port))!)
		listener = try NWListener(using: .tcp, on: .any)
		await withCheckedContinuation { ready in
			listener.stateUpdateHandler = { if $0 == .ready { ready.resume() } }
			listener.newConnectionHandler = { [weak self] in self?.pass($0) }
			listener.start(queue: queue)
		}
	}

	/// How to connect through it.
	var configuration: URLSessionConfiguration {
		let configuration = URLSessionConfiguration.ephemeral
		configuration.proxyConfigurations = [ProxyConfiguration(socksv5Proxy: .hostPort(host: "127.0.0.1", port: listener.port!))]
		return configuration
	}

	/// Closes it for the connections there are, and for as many of the next ones.
	func close(next: Int) {
		queue.sync {
			for link in links { link.isClosed = true }
			closed = next
		}
	}

	private func pass(_ phone: NWConnection) {
		let (link, out) = (Link(), NWConnection(to: pc, using: .tcp))
		link.isClosed = closed > 0
		closed = max(0, closed - 1)
		links.append(link)
		for connection in [phone, out] { connection.start(queue: queue) }
		// The greeting with its methods, then the request with an IPv4 address: whatever it asks for, it gets the PC.
		phone.receive(minimumIncompleteLength: 3, maximumLength: 64) { _, _, _, _ in
			phone.send(content: Data([5, 0]), completion: .idempotent)
			phone.receive(minimumIncompleteLength: 10, maximumLength: 64) { _, _, _, _ in
				phone.send(content: Data([5, 0, 0, 1, 0, 0, 0, 0, 0, 0]), completion: .idempotent)
				self.copy(from: phone, to: out) { !link.isClosed }
				self.copy(from: out, to: phone) { true }
			}
		}
	}

	private func copy(from: NWConnection, to: NWConnection, while isOpen: @escaping () -> Bool) {
		from.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isLast, error in
			if let data, isOpen() { to.send(content: data, completion: .idempotent) }
			if isLast || error != nil { return to.cancel() }
			self.copy(from: from, to: to, while: isOpen)
		}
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

	var session = remote.session(pid)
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

	// The terminal can show another conversation by the time a message arrives.
	await #expect(throws: LinkError.refused("Another conversation is open there now")) {
		_ = try await session.run(Wire.Command.Prompt(message: "for another one", sessionId: "another"))
	}

	// Stopped and opened at the same moment, both get their answer.
	for _ in 0..<5 {
		await remote.close(pid)
		async let stopped: Void = remote.interrupt(pid)
		await Task.yield()
		session = remote.session(pid)
		try await stopped
		try await wait("the session, opened while it was stopped") { session.isCurrent }
	}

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
	#expect(!session.entries.contains { $0.text == "for another one" })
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

	// A network that takes nothing from the phone any more, while what the PC says still arrives.
	await remote.stop()
	let valve = try await Valve(to: pc.endpoint)
	var through = pc
	// Not an address of this computer: those are reached without the proxy.
	through.endpoint.host = "10.99.99.99"
	let weak = Remote(through, key: key) { _ in valve.configuration }
	await weak.start()
	let held = weak.session(session.pid)
	try await wait("the session through the valve") { weak.isCurrent && held.isCurrent }
	// The connection after the one that is held hangs from its first byte.
	valve.close(next: 1)
	held.send("through the valve")
	await #expect(throws: LinkError.disconnected) { try await weak.ask(.usage, for: Usage.self) }
	try await wait("the word that it takes long") { weak.isLate }
	try await wait("a connection that works", seconds: 20) { weak.isCurrent && !weak.isLate && held.isCurrent }
	try await wait("the message, once", seconds: 20) { held.outbox.isEmpty && held.status.working == false && held.entries.last?.text.contains("through the valve") == true }
	let sent = held.entries.filter { $0.message?.role == "user" && $0.text == "through the valve" }
	#expect(sent.count == 1)
	await weak.stop()

	// What the phone kept opens the session full, before any connection.
	try await Task.sleep(for: .milliseconds(500))
	let kept = Remote(pc, key: key)
	let again = kept.session(held.pid)
	#expect(again.entries.last?.id == held.entries.last?.id)
	await kept.forget()
	#expect(Remote(pc, key: key).sessions.isEmpty)

	// An unknown phone is told so, and does not keep trying.
	let stranger = Remote(PairedPC(endpoint: pc.endpoint, device: UUID().uuidString, name: "x"), key: TestKey())
	await stranger.start()
	try await wait("the refusal") { if case .refused = stranger.state { true } else { false } }
	#expect(stranger.sessions.isEmpty)
	await remote.stop()
}
