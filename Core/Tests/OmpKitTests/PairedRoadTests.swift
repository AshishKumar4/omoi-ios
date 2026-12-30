#if os(macOS)
	import AppKit
	import Foundation
	import OmpRpc
	import Testing

	@testable import OmpKit

	/// A pairing link of a real `omp remote serve` with its own home, tmux server and scripted model
	/// (a runner gives it in `OMP_PAIRED_LINK`). Lines `OMOI RESTART`, `OMOI STOP` and `OMOI START` ask the runner to restart the
	/// service, to stop it and to start it.
	private let pairedLink = ProcessInfo.processInfo.environment["OMP_PAIRED_LINK"]

	/// Its own name: the order tests have an `until` of the same form for the whole module.
	@MainActor private func reach(_ what: String, seconds: Double = 20, for condition: () -> Bool) async throws {
		let end = Date.now.addingTimeInterval(seconds)
		while !condition() {
			guard Date.now < end else { throw LinkError.refused("Timed out waiting for \(what)") }
			try await Task.sleep(for: .milliseconds(20))
		}
	}

	/// Says to the runner what to do with the service, and waits a moment for it.
	private func ask(_ word: String) async throws {
		print("OMOI \(word)")
		fflush(stdout)
		try await Task.sleep(for: .seconds(3))
	}

	/// A small picture, as one is pasted.
	private func picture() throws -> Data {
		let image = NSImage(size: NSSize(width: 64, height: 48), flipped: false) { rect in
			NSColor.systemOrange.setFill()
			rect.fill()
			return true
		}
		let bitmap = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init))
		return try #require(bitmap.representation(using: .jpeg, properties: [:]))
	}

	/// The road the Mac app takes to a paired PC, the whole way: pairing with this Mac's Secure Enclave, a conversation
	/// with a picture, a terminal opened, typed into, pasted into, split and closed, a sleep, a check after another
	/// network, the service restarting, and a computer that is off when the app starts.
	@Test(.enabled(if: pairedLink != nil)) @MainActor func thePairedRoadCarriesEverything() async throws {
		let run = String(UUID().uuidString.prefix(6)).lowercased()
		let code = try #require(PairingCode(pairedLink ?? ""))
		let key = try EnclaveKey()
		let pc = try await pair(code, as: "Mac test", key: key) { step in if case .compare(let digits) = step { print("COMPARE \(digits)") } }
		// The key lives on as its wrapped form, as the app keeps it.
		let kept = try EnclaveKey(stored: key.stored)
		let remote = Remote(pc, key: kept)
		remote.followsTerminals = true
		await remote.start()
		try await reach("the list and the terminals") { remote.isCurrent && remote.sessions.contains { $0.controllable } && !remote.terminals.isEmpty }
		#expect(remote.features.contains("terminals"))

		// A conversation, with a picture.
		let pid = try #require(remote.sessions.first { $0.controllable }).pid
		let session = remote.session(pid)
		try await reach("the session") { session.isCurrent }
		session.send("road picture \(run)", images: [try picture()])
		try await reach("the reply", seconds: 40) { session.outbox.isEmpty && session.entries.contains { $0.message?.role == "assistant" && $0.text.contains("road picture \(run)") } }
		#expect(session.turns.contains { $0.prompt?.text.contains("road picture \(run)") == true && $0.prompt?.images == 1 })

		// A terminal of its own: started, shown at this size, typed and pasted into, split, closed.
		let home = try #require(remote.home)
		let started = try await remote.ask(.startTerminal(in: home), for: StartedTerminal.self).terminal
		try await reach("the new terminal in the list") { remote.terminals.contains { $0.id == started.id } }
		let pane = try #require(started.activePane)
		let screen = Screen(pane, in: remote, sizes: true)
		screen.open(columns: 90, rows: 24)
		try await reach("its first picture") { screen.hasShown && screen.takesInput }
		#expect(screen.send([.text("echo typed-\(run)"), .key("Enter")]))
		try await reach("what was typed") { screen.shownText.contains("\ntyped-\(run)") }
		#expect(screen.send([.paste("echo pasted-\(run)"), .key("Enter")]))
		try await reach("what was pasted") { screen.shownText.contains("\npasted-\(run)") }
		_ = try await screen.run("split-window -h")
		try await reach("the split") { remote.terminals.first { $0.id == started.id }?.panes.count == 2 }

		// A sleep: the connection goes, what is written meanwhile goes once it is back, once.
		await remote.stop()
		try await reach("the loss") { !session.isCurrent }
		session.send("while asleep \(run)")
		await remote.start()
		try await reach("the message of the sleep", seconds: 40) { session.isCurrent && session.outbox.isEmpty && session.entries.contains { $0.message?.role == "assistant" && $0.text.contains("while asleep \(run)") } }
		#expect(session.entries.count { $0.message?.role == "user" && $0.text == "while asleep \(run)" } == 1)
		try await reach("the screen again") { screen.takesInput }

		// Another network: the connection is asked whether it still answers, and goes on.
		await remote.check()
		#expect(remote.state == .online)

		// The service restarts: everything comes back by itself.
		try await ask("RESTART")
		try await reach("the service again", seconds: 60) { remote.isCurrent && session.isCurrent && screen.takesInput }
		#expect(screen.send([.text("echo after-\(run)"), .key("Enter")]))
		try await reach("typing after the restart") { screen.shownText.contains("\nafter-\(run)") }
		let split = try #require(remote.terminals.first { $0.id == started.id })
		screen.close()
		_ = try await remote.ask(.close(split.id, panes: split.panes.map(\.named)))
		try await reach("the closed terminal gone") { !remote.terminals.contains { $0.id == started.id } }
		await remote.stop()

		// A computer that is off when the app starts: it says so, and comes by itself once it is on.
		try await ask("STOP")
		let later = Remote(pc, key: kept)
		await later.start()
		try await reach("the word that it is away", seconds: 15) { later.isLate && !later.isCurrent }
		try await ask("START")
		try await reach("the computer once it is on", seconds: 60) { later.isCurrent && !later.sessions.isEmpty }
		await later.stop()
	}
#endif
