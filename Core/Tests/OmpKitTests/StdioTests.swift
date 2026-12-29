#if os(macOS) || os(Linux)
	import Foundation
	import OmpRpc
	import Testing

	@testable import OmpKit

	/// A command that starts `omp remote stdio` of a test home with a scripted model, as a JSON array.
	private let stdio = ProcessInfo.processInfo.environment["OMP_STDIO"].flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) }

	@MainActor private func wait(_ what: String, seconds: Double = 20, for condition: () -> Bool) async throws {
		let end = Date.now.addingTimeInterval(seconds)
		while !condition() {
			guard Date.now < end else { throw LinkError.refused("Timed out waiting for \(what)") }
			try await Task.sleep(for: .milliseconds(10))
		}
	}

	/// The scripted model answers with the end of what it was told.
	@MainActor private func replied(to text: String, in session: Session) -> Bool {
		guard let asked = session.entries.lastIndex(where: { $0.message?.role == "user" && $0.text == text }) else { return false }
		return session.entries[asked...].contains { $0.message?.role == "assistant" && $0.text.contains(text) }
	}

	@MainActor private func computer(_ executable: String, _ arguments: [String]) -> Remote {
		Remote(name: "test", copy: "stdio-test-\(UUID().uuidString)", connection: Connection(watching: []) {
			PipeLink(.custom(executable, arguments, place: "the test computer"))
		})
	}

	@Test(.enabled(if: stdio != nil)) @MainActor func followsASessionThroughStdio() async throws {
		let command = try #require(stdio)
		let remote = computer(command[0], Array(command.dropFirst()))
		await remote.start()
		try await wait("the session list") { remote.isCurrent && remote.sessions.contains { $0.controllable } }
		#expect(remote.state == .online && remote.problem == nil)
		let pid = try #require(remote.sessions.first { $0.controllable }).pid

		// The test home keeps its conversation from one run to the next.
		let run = UUID().uuidString.prefix(8)
		let (hello, away) = ("hello from the desk \(run)", "written while away \(run)")
		let session = remote.session(pid)
		try await wait("the session") { session.isCurrent }
		#expect(session.status.model?.id == "fake")
		session.send(hello)
		try await wait("the reply") { session.outbox.isEmpty && replied(to: hello, in: session) }

		// The end of the pipe ends the hub; what was written meanwhile goes out once it is back.
		await remote.stop()
		try await wait("the loss") { !session.isCurrent }
		session.send(away)
		await remote.start()
		try await wait("the message written while away, and its reply") { session.outbox.isEmpty && replied(to: away, in: session) }
		#expect(session.entries.count { $0.text == away } == 1)
		#expect(Set(session.entries.map(\.id)).count == session.entries.count)
		await remote.forget()
	}

	/// What a shell or ssh wrote last says why a computer is away: as a sentence where the case is known, and the
	/// computer is not asked again until the user did something about it.
	@Test @MainActor func aPipeThatEndsSaysWhy() async throws {
		let missing = computer("/bin/sh", ["-c", "echo 'sh: 1: omp: not found' >&2; exit 127"])
		await missing.start()
		try await wait("the refusal") { if case .refused = missing.state { true } else { false } }
		#expect(missing.state == .refused("omp is not installed on the test computer, or not on the PATH of its login shell."))
		await missing.forget()

		let broken = computer("/bin/sh", ["-c", "echo 'one line'; echo 'Error: the hub broke' >&2; exit 3"])
		await broken.start()
		try await wait("the reason") { broken.problem != nil }
		#expect(broken.problem == "Error: the hub broke")
		#expect(broken.state != .online)
		await broken.forget()

		// What a login shell prints before the hub is no frame of it.
		let chatty = computer("/bin/sh", ["-c", #"echo 'Welcome!'; echo '{"t":"ready","name":"chatty","v":1,"features":["terminals"],"home":"/home/a"}'; echo '{"t":"sessions","sessions":[]}'; cat >/dev/null"#])
		await chatty.start()
		try await wait("the hub") { chatty.isCurrent }
		#expect(chatty.name == "chatty" && chatty.features == ["terminals"])
		#expect(chatty.short("/home/a/work/shop") == "~/work/shop" && chatty.short("/home/ab") == "/home/ab")
		await chatty.forget()
	}
#endif
