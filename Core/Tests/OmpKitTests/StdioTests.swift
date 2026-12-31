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
		guard let asked = session.conversation.entries.lastIndex(where: { $0.message?.role == "user" && $0.text == text }) else { return false }
		return session.conversation.entries[asked...].contains { $0.message?.role == "assistant" && $0.text.contains(text) }
	}

	@MainActor private func computer(_ executable: String, _ arguments: [String]) -> Remote {
		Remote(name: "test", copy: "stdio-test-\(UUID().uuidString)", connection: Connection(watching: []) {
			PipeLink(.custom(executable, arguments, place: "the test computer"))
		})
	}

	/// One at a time: Linux's Foundation starts a process with every descriptor open then closed in the child, except
	/// that it reads which ones are open before another thread makes the socket that tells of its own child's end
	/// (swift-corelibs-foundation 6.2, Process.swift:957-965). A process started meanwhile keeps that socket open, and
	/// the end of a short one is told only once that one ends: `ended()` waits as long. Darwin closes them
	/// in the child itself (POSIX_SPAWN_CLOEXEC_DEFAULT), so the app is not concerned.
	@Suite(.serialized) struct Pipes {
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
			try await wait("the session") { session.conversation.isCurrent }
			#expect(session.conversation.status.model?.id == "fake")
			session.conversation.send(hello)
			try await wait("the reply") { session.conversation.outbox.isEmpty && replied(to: hello, in: session) }

			// The end of the pipe ends the hub; what was written meanwhile goes out once it is back.
			await remote.stop()
			try await wait("the loss") { !session.conversation.isCurrent }
			session.conversation.send(away)
			await remote.start()
			try await wait("the message written while away, and its reply") { session.conversation.outbox.isEmpty && replied(to: away, in: session) }
			#expect(session.conversation.entries.count { $0.text == away } == 1)
			#expect(Set(session.conversation.entries.map(\.id)).count == session.conversation.entries.count)
			await remote.forget()
		}

		/// A PC that knows numbers (CONTRACT 3c): a message written while the agent works is listed as taken and stays
		/// until its entry, which carries its number; a repeat of it is taken once.
		@Test(.enabled(if: stdio != nil && ProcessInfo.processInfo.environment["OMP_NUMBERS"] != nil)) @MainActor func aNumberedMessageThroughStdio() async throws {
			let command = try #require(stdio)
			let remote = computer(command[0], Array(command.dropFirst()))
			await remote.start()
			try await wait("the session list") { remote.isCurrent && remote.sessions.contains { $0.controllable } }
			let session = remote.session(try #require(remote.sessions.first { $0.controllable }).pid)
			try await wait("the session") { session.conversation.isCurrent }
			#expect(session.conversation.status.taken != nil)

			let run = UUID().uuidString.prefix(8)
			let busy = "while it works \(run)"
			session.conversation.send("slow \(run)")
			try await wait("the work") { session.conversation.status.working == true }
			session.conversation.send(busy)
			try await wait("taken while it works") { session.conversation.outbox.contains { $0.text == busy && $0.isTaken } }
			let number = try #require(session.conversation.outbox.first { $0.text == busy }?.id)
			#expect(session.conversation.status.taken?.contains { $0.submission == number } == true)
			try await wait("its entry, with its number", seconds: 40) { !session.conversation.outbox.contains { $0.text == busy } }
			#expect(session.conversation.entries.filter { $0.message?.submission == number }.count == 1)

			// The same number again: answered, and not taken a second time.
			_ = try await session.run(Wire.Command.Prompt(message: busy, streamingBehavior: .steer, sessionId: session.conversation.sessionId, submission: number))
			try await Task.sleep(for: .seconds(2))
			#expect(session.conversation.entries.filter { $0.message?.submission == number }.count == 1 && session.conversation.status.taken?.isEmpty == true)
			await remote.forget()
		}

		/// A view that follows (CONTRACT 3b): the pane it shows ends, and it goes on with the one tmux made active, where
		/// what is typed goes then. One that does not follow ends with its pane.
		@Test(.enabled(if: stdio != nil && ProcessInfo.processInfo.environment["OMP_FOLLOWS"] != nil)) @MainActor func aViewFollowsThroughStdio() async throws {
			let command = try #require(stdio)
			let remote = computer(command[0], Array(command.dropFirst()))
			remote.followsTerminals = true
			await remote.start()
			try await wait("the terminals") { remote.isCurrent && remote.features.contains("terminals") && !remote.terminals.isEmpty }
			let started = try await remote.ask(.startTerminal(in: try #require(remote.terminals.first).cwd), for: StartedTerminal.self).terminal
			let first = try #require(started.activePane)
			// A command goes only to a pane that shows.
			let shown = Screen(first, in: remote, sizes: false)
			shown.open(columns: 40, rows: 10)
			try await wait("the first pane") { shown.hasShown }
			_ = try await remote.ask(.command("split-window -h", on: first))
			try await wait("the second pane") { remote.terminals.first { $0.id == started.id }?.panes.count == 2 }
			let split = try #require(remote.terminals.first { $0.id == started.id })
			let second = try #require(split.panes.first { $0.id != first.id })
			let following = Screen(second, in: remote, sizes: false, follows: true)
			following.open(columns: 40, rows: 10)
			let plain = Screen(second, in: remote, sizes: false)
			plain.open(columns: 40, rows: 10)
			try await wait("both screens") { following.hasShown && plain.hasShown }

			following.send([.text("exit"), .key("Enter")])
			try await wait("the view on the pane left", seconds: 20) { following.pane.named == first.named }
			#expect(following.ended == nil)
			try await wait("the other view's end") { plain.ended != nil }
			following.send([.text("echo followed-$((6*7))"), .key("Enter")])
			try await wait("what the pane left wrote") { following.lines.contains { $0.text == "followed-42" } }

			try await wait("the list with one pane") { remote.terminals.first { $0.id == started.id }?.panes.count == 1 }
			let now = try #require(remote.terminals.first { $0.id == started.id })
			_ = try await remote.ask(.close(started.id, panes: now.panes.map(\.named)))
			try await wait("the end of the view") { following.ended != nil }
			await remote.forget()
		}

		/// A terminal of the test home: started, shown at the size it is given, typed into, its history read, and closed.
		@Test(.enabled(if: stdio != nil)) @MainActor func showsATerminalThroughStdio() async throws {
			let command = try #require(stdio)
			let remote = computer(command[0], Array(command.dropFirst()))
			remote.followsTerminals = true
			await remote.start()
			try await wait("the terminals") { remote.isCurrent && remote.features.contains("terminals") && !remote.terminals.isEmpty }
			let home = try #require(remote.home)
			#expect(remote.short(home + "/work") == "~/work")

			let started = try await remote.ask(.startTerminal(in: try #require(remote.terminals.first).cwd), for: StartedTerminal.self).terminal
			try await wait("the new terminal in the list") { remote.terminals.contains { $0.id == started.id } }
			let pane = try #require(started.activePane)
			let screen = Screen(pane, in: remote, sizes: true)
			screen.open(columns: 70, rows: 20)
			try await wait("its screen") { screen.hasShown && screen.columns == 70 && screen.rows == 20 }
			screen.send([.text("echo hello-$((6*7))"), .key("Enter")])
			try await wait("what the shell wrote") { screen.lines.contains { $0.text == "hello-42" } }
			#expect(screen.lines.contains { $0.text.hasSuffix("echo hello-$((6*7))") })

			// Lines that leave the screen are history, and are read again by their numbers.
			screen.send([.text("seq 1 60"), .key("Enter")])
			try await wait("the end of the numbers") { screen.lines.contains { $0.text == "60" } }
			#expect(screen.top > screen.first)
			await screen.loadHistory(from: screen.first, to: screen.top)
			let numbers = screen.history.keys.sorted()
			#expect(numbers.first == screen.first && numbers.last == screen.top - 1 && numbers.count == screen.top - screen.first)
			let all = numbers.compactMap { screen.history[$0]?.text } + screen.lines.map(\.text)
			#expect(all.firstIndex(of: "1").map { Array(all[$0..<($0 + 60)]) } == (1...60).map(String.init))

			// The user's own tmux keys.
			let bindings = try await remote.ask(.bindings(of: started.id), for: Bindings.self)
			#expect(bindings.prefix == "C-b" && bindings.keys.contains { $0.key == "%" && $0.command.hasPrefix("split-window -h") })
			// A key's command runs in tmux on the pane, as the prefix and % run it.
			_ = try await remote.ask(.command("split-window -h", on: pane))
			try await wait("the second pane") { remote.terminals.first { $0.id == started.id }?.panes.count == 2 }
			let split = try #require(remote.terminals.first { $0.id == started.id })
			// Only with exactly its panes: one that came meanwhile is not closed unasked.
			await #expect(throws: LinkError.self) { _ = try await remote.ask(.close(started.id, panes: started.panes.map(\.named))) }
			#expect(remote.terminals.contains { $0.id == started.id })

			_ = try await remote.ask(.close(started.id, panes: split.panes.map(\.named)))
			try await wait("the end of the view") { screen.ended != nil }
			try await wait("the terminal gone from the list") { !remote.terminals.contains { $0.id == started.id } }
			await remote.forget()
		}

		/// Over ssh a network can go away without a word: the hub is asked, and one that answers nothing in time says so. The
		/// connection decides what goes (ReachTests: only for a spare that works); closing ends what waits.
		@Test func anSSHLinkThatAnswersNothingSaysSo() async throws {
			let ready = #"echo '{"t":"ready","v":1}'"#
			let answering = PipeLink(.init(executable: URL(filePath: "/bin/sh"), arguments: ["-c", #"\#(ready); while read line; do echo '{"t":"result","id":"alive","error":"Unknown request: alive"}'; done"#], environment: nil, place: "a", isSSH: true))
			try await answering.open()
			#expect(await answering.answers(within: 3))
			answering.close()
			let silent = PipeLink(.init(executable: URL(filePath: "/bin/sh"), arguments: ["-c", "\(ready); cat >/dev/null"], environment: nil, place: "b", isSSH: true))
			try await silent.open()
			#expect(await !silent.answers(within: 0.5))
			silent.close()
			await #expect(throws: (any Error).self) { while true { _ = try await silent.receive() } }

			// A hub that reads nothing more: a big paste fills the pipe and holds its write up for good. The question does not
			// wait behind it, and closing ends the write.
			let stuck = PipeLink(.init(executable: URL(filePath: "/bin/sh"), arguments: ["-c", "\(ready); exec sleep 5"], environment: nil, place: "c", isSSH: true))
			try await stuck.open()
			let paste = Task { try await stuck.send(Data(repeating: 0x61, count: 4 << 20)) }
			let asked = ContinuousClock.now
			#expect(await !stuck.answers(within: 0.5))
			#expect(asked.duration(to: .now) < .seconds(3))
			stuck.close()
			await #expect(throws: (any Error).self) { try await paste.value }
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
	}
#endif
