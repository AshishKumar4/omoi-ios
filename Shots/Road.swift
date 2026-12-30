import AppKit
import OmpKit

/// The paired road inside an app bundle, as the app takes it: its Info.plist and App Transport Security, the Secure
/// Enclave key of this Mac, a pairing, the list, a session followed and written to, a terminal opened, typed into and
/// closed. Headless: the tool is background-only and never active.
///   open -g -j -n OmoiShots.app --args road <pairing link> <log file>
@MainActor enum Road {
	static func main(link: String, log: URL) -> Never {
		FileManager.default.createFile(atPath: log.path, contents: nil)
		Task {
			let passed: Bool
			do {
				try await run(link, log: log)
				passed = true
			} catch {
				say("FAILED \(error.localizedDescription)", in: log)
				passed = false
			}
			say(passed ? "ROAD OK" : "ROAD FAILED", in: log)
			exit(passed ? 0 : 1)
		}
		RunLoop.main.run()
		exit(1)
	}

	private static func run(_ link: String, log: URL) async throws {
		let run = String(UUID().uuidString.prefix(6)).lowercased()
		guard let code = PairingCode(link) else { throw LinkError.refused("Not a pairing link") }
		let key = try EnclaveKey()
		let pc = try await pair(code, as: "Mac road", key: key) { step in
			if case .compare(let digits) = step { await MainActor.run { say("compare \(digits)", in: log) } }
		}
		say("paired with \(pc.name)", in: log)
		let remote = Remote(pc, key: try EnclaveKey(stored: key.stored))
		remote.followsTerminals = true
		await remote.start()
		defer { Task { await remote.forget() } }
		try await until("the list and the terminals", log: log) { remote.isCurrent && remote.sessions.contains { $0.controllable } && !remote.terminals.isEmpty }
		say("listed: \(remote.sessions.count) sessions, \(remote.terminals.count) terminals, features \(remote.features.sorted())", in: log)

		let pid = try required(remote.sessions.first { $0.controllable }?.pid, "a session to follow")
		let session = remote.session(pid)
		try await until("the session", log: log) { session.isCurrent }
		say("following \(pid): \(session.entries.count) entries", in: log)
		let message = "road in an app \(run)"
		session.send(message)
		try await until("the reply", seconds: 60, log: log) { session.outbox.isEmpty && session.entries.contains { $0.message?.role == "assistant" && $0.text.contains(message) } }
		say("sent and answered: \(message)", in: log)

		let home = try required(remote.home, "the home folder")
		let started = try await remote.ask(.startTerminal(in: home), for: StartedTerminal.self).terminal
		try await until("the new terminal", log: log) { remote.terminals.contains { $0.id == started.id } }
		let screen = Screen(try required(started.activePane, "its pane"), in: remote, sizes: true)
		screen.open(columns: 80, rows: 24)
		try await until("its screen", log: log) { screen.hasShown && screen.takesInput }
		screen.send([.text("echo road-$((6*7))"), .key("Enter")])
		try await until("what the shell wrote", log: log) { screen.shownText.contains("\nroad-42") }
		say("terminal: typed and shown", in: log)
		screen.close()
		let shown = try required(remote.terminals.first { $0.id == started.id }, "the terminal in the list")
		_ = try await remote.ask(.close(shown.id, panes: shown.panes.map(\.named)))
		try await until("the terminal closed", log: log) { !remote.terminals.contains { $0.id == started.id } }
		say("terminal closed", in: log)
	}

	private static func required<Value>(_ value: Value?, _ what: String) throws -> Value {
		guard let value else { throw LinkError.refused("No \(what)") }
		return value
	}

	private static func until(_ what: String, seconds: Double = 30, log: URL, _ condition: () -> Bool) async throws {
		let end = Date.now.addingTimeInterval(seconds)
		while !condition() {
			guard Date.now < end else { throw LinkError.refused("Timed out waiting for \(what)") }
			try await Task.sleep(for: .milliseconds(50))
		}
	}

	static func say(_ line: String, in log: URL) {
		guard let handle = try? FileHandle(forWritingTo: log) else { return }
		handle.seekToEndOfFile()
		handle.write(Data("\(Date.now.formatted(date: .omitted, time: .standard)) \(line)\n".utf8))
		try? handle.close()
	}
}
