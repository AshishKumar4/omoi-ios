#if os(macOS) || os(Linux)
	import Foundation
	import Synchronization

	/// A hub on the standard input and output of a process: `omp remote stdio` on this computer, or the same through
	/// the user's own `ssh` on another one. Whoever can start it is the user, so there is nothing to prove.
	/// Unchecked: the process and its pipes are only touched as `Process` allows from any thread, the rest under `state`.
	public final class PipeLink: Link, @unchecked Sendable {
		/// What starts the hub, and how to say why it did not.
		public struct Command: Sendable {
			public var executable: URL
			public var arguments: [String]
			public var environment: [String: String]?
			/// Where the hub runs, in words for the user: "this Mac", or the name of a host.
			public var place: String
			/// It goes through ssh, whose own failures have words of their own.
			public var isSSH: Bool
		}

		private struct State {
			var lines: [Data] = []
			var waiting: CheckedContinuation<Data?, Never>?
			var buffer = Data()
			var isOver = false
			/// The end of what it wrote on its standard error.
			var errors = Data()
			var hasLaunched = false
			var hasExited = false
			/// When the hub last wrote a line.
			var heard = ContinuousClock.now
			var exits: [CheckedContinuation<Void, Never>] = []
		}

		private let command: Command
		private let process = Process()
		private let input = Pipe()
		private let output = Pipe()
		private let errors = Pipe()
		private let state = Mutex(State())
		private let writes = DispatchQueue(label: "omp.pipe")

		public init(_ command: Command) {
			self.command = command
			_ = Self.writesFailQuietly
		}

		/// A write to a hub that has ended fails with an error; by default the system would end the whole app for it.
		private static let writesFailQuietly: Void = { signal(SIGPIPE, SIG_IGN) }()

		/// Starts the process, and waits for the hub to say it is ready. What a login shell prints before that is no frame.
		public func open() async throws {
			process.executableURL = command.executable
			process.arguments = command.arguments
			if let environment = command.environment { process.environment = environment }
			process.standardInput = input
			process.standardOutput = output
			process.standardError = errors
			output.fileHandleForReading.readabilityHandler = { [weak self] handle in self?.read(handle.availableData) }
			errors.fileHandleForReading.readabilityHandler = { [weak self] handle in self?.keep(error: handle.availableData) }
			process.terminationHandler = { [weak self] _ in self?.exited() }
			try state.withLock { state in
				// Closed before it began.
				guard !state.isOver else { throw LinkError.disconnected }
				do { try process.run() } catch { throw LinkError.refused("Could not start omp on \(command.place): \(error.localizedDescription)") }
				state.hasLaunched = true
			}
			while let line = await nextLine() {
				if (try? JSONDecoder().decode(Ready.self, from: line))?.t == "ready" {
					state.withLock { $0.lines.insert(line, at: 0) }
					return
				}
			}
			throw await ended(beforeReady: true)
		}

		public func send(_ json: Data) async throws {
			let handle = input.fileHandleForWriting
			try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
				writes.async {
					do {
						try handle.write(contentsOf: json + [0x0A])
						done.resume()
					} catch { done.resume(throwing: LinkError.disconnected) }
				}
			}
		}

		public func receive() async throws -> Data {
			guard let line = await nextLine() else { throw await ended(beforeReady: false) }
			return line
		}

		/// Whether the hub still answers. Here a process cannot lose its way; over ssh the network can go away without a
		/// word, so the hub is asked something, and any line from it in time is the answer. One that does not answer is
		/// closed.
		public func answers(within seconds: Double) async -> Bool {
			guard process.isRunning else { return false }
			guard command.isSSH else { return true }
			let asked = ContinuousClock.now
			// No request of that name exists: the hub answers that it does not know it, at once. The question waits behind
			// what is being written, which a full pipe can hold up for good: the time runs from now all the same.
			Task { try? await send(Data(#"{"id":"alive","op":"alive"}"#.utf8)) }
			while asked.duration(to: .now) < .seconds(seconds) {
				if state.withLock({ $0.heard > asked }) { return true }
				try? await Task.sleep(for: .milliseconds(50))
			}
			close()
			return false
		}

		/// The end of its input ends the hub at once; ssh is ended as well, which may wait for a network that is gone. The
		/// process is ended first: a write held up by a full pipe fails then, and what waits behind it goes.
		public func close() {
			if process.isRunning { process.terminate() }
			writes.async { [input] in try? input.fileHandleForWriting.close() }
			read(Data())
		}

		private struct Ready: Decodable { var t: String }

		private func nextLine() async -> Data? {
			await withCheckedContinuation { waiting in
				let line: Data?? = state.withLock { state in
					if !state.lines.isEmpty { return .some(state.lines.removeFirst()) }
					if state.isOver { return .some(nil) }
					state.waiting = waiting
					return nil
				}
				if let line { waiting.resume(returning: line) }
			}
		}

		/// Splits what came into lines; nothing at all is the end.
		private func read(_ data: Data) {
			let waiting: (CheckedContinuation<Data?, Never>, Data?)? = state.withLock { state in
				if data.isEmpty {
					state.isOver = true
					output.fileHandleForReading.readabilityHandler = nil
				} else {
					state.buffer.append(data)
					while let end = state.buffer.firstIndex(of: 0x0A) {
						let line = state.buffer[state.buffer.startIndex..<end]
						state.buffer.removeSubrange(state.buffer.startIndex...end)
						if !line.isEmpty {
							state.lines.append(Data(line))
							state.heard = .now
						}
					}
				}
				guard let waiting = state.waiting, !state.lines.isEmpty || state.isOver else { return nil }
				state.waiting = nil
				return (waiting, state.lines.isEmpty ? nil : state.lines.removeFirst())
			}
			if let (waiting, line) = waiting { waiting.resume(returning: line) }
		}

		private func exited() {
			let exits = state.withLock { state in
				state.hasExited = true
				defer { state.exits = [] }
				return state.exits
			}
			for exit in exits { exit.resume() }
			read(Data())
		}

		private func exit() async {
			await withCheckedContinuation { exit in
				let hasExited = state.withLock { state in
					if !state.hasExited { state.exits.append(exit) }
					return state.hasExited
				}
				if hasExited { exit.resume() }
			}
		}

		private func keep(error data: Data) {
			guard !data.isEmpty else { return errors.fileHandleForReading.readabilityHandler = nil }
			state.withLock { $0.errors = ($0.errors + data).suffix(4096) }
		}

		/// What the login shell over ssh ends with when there is no omoi and omp did not start a hub.
		static let notOmoi: Int32 = 120

		/// Why it ended, as one sentence for the user where the case is known, else in the words of what failed.
		private func ended(beforeReady: Bool) async -> any Error {
			guard state.withLock(\.hasLaunched) else { return LinkError.disconnected }
			await exit()
			// What it wrote last may still be on its way.
			keep(error: errors.fileHandleForReading.availableData)
			let text = String(decoding: state.withLock(\.errors), as: UTF8.self)
			let last = text.split(whereSeparator: \.isNewline).last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
			let place = command.place
			if process.terminationReason == .uncaughtSignal || process.terminationStatus == 0 { return Ended("The connection to \(place) was lost.") }
			// An omp that never said it was ready, where there was no omoi to start, is oh-my-pi's own: it has no hub.
			let isOhMyPi = process.terminationStatus == Self.notOmoi || !command.isSSH && command.executable.lastPathComponent == "omp" && process.terminationStatus != 127
			if beforeReady, isOhMyPi {
				return LinkError.refused("The omp on \(place) is oh-my-pi's own, not Omoi. Install Omoi there: curl -fsSL https://omoi.sh/install | bash")
			}
			switch process.terminationStatus {
			case 127: return LinkError.refused("omp is not installed on \(place), or not on the PATH of its login shell.")
			// ssh's own failures; it says no more than its words.
			case 255 where command.isSSH:
				if text.contains("Permission denied") { return LinkError.refused("\(place) did not accept your SSH key.") }
				if text.contains("Host key verification failed") { return LinkError.refused("This Mac does not know \(place) yet. Run ssh \(place) once in Terminal to trust it.") }
				if text.contains("Could not resolve hostname") { return Ended("\(place) is not a name this Mac can find.") }
				if text.contains("Connection refused") { return Ended("\(place) refuses SSH connections.") }
				if text.contains("timed out") || text.contains("No route to host") || text.contains("Network is unreachable") {
					return Ended("\(place) does not answer. It may be asleep or offline.")
				}
				return Ended(last.isEmpty ? "ssh to \(place) failed." : last)
			default: return Ended(last.isEmpty ? "omp on \(place) ended (\(process.terminationStatus))." : last)
			}
		}

		/// It ended for a reason that can pass by itself; it is tried again.
		struct Ended: LocalizedError {
			let reason: String
			init(_ reason: String) { self.reason = reason }
			var errorDescription: String? { reason }
		}
	}

	extension PipeLink.Command {
		/// `omoi remote stdio` on this Mac, found on the PATH of the user's shell; `omp` where omoi is not installed by that
		/// name, as where the installer left the name omp to oh-my-pi.
		public static func here(path: String, place: String = "this Mac") -> Self? {
			let folders = path.split(separator: ":").map { URL(filePath: String($0)) }
			let found = ["omoi", "omp"].lazy.compactMap { name in folders.map { $0.appending(path: name) }.first { FileManager.default.isExecutableFile(atPath: $0.path) } }.first
			guard let found else { return nil }
			var environment = ProcessInfo.processInfo.environment
			environment["PATH"] = path
			return Self(executable: found, arguments: ["remote", "stdio"], environment: environment, place: place, isSSH: false)
		}

		/// `omoi remote stdio` on another computer, or `omp` where there is no omoi, through the user's own ssh and its
		/// configuration, found on the PATH of the login shell there.
		public static func ssh(_ host: String) -> Self {
			Self(
				executable: URL(filePath: "/usr/bin/ssh"),
				// Compressed, the frames are about as small as they get. Nobody could answer a question of ssh here; it says
				// what it wanted instead.
				arguments: ["-C", "-T", "-o", "BatchMode=yes", host, #"exec "$SHELL" -lc 'command -v omoi >/dev/null && exec omoi remote stdio; command -v omp >/dev/null || exit 127; omp remote stdio || exit \#(PipeLink.notOmoi)'"#],
				environment: nil, place: host, isSSH: true)
		}

		/// Any command that speaks the hub on its standard input and output, as tests reach a hub elsewhere.
		public static func custom(_ executable: String, _ arguments: [String], place: String) -> Self {
			Self(executable: URL(filePath: executable), arguments: arguments, environment: nil, place: place, isSSH: false)
		}
	}

	/// The environment the user's shell sets up, which an app started from the Finder does not have: tools such as omp
	/// are often only on the PATH that an interactive shell builds.
	public enum ShellEnvironment {
		private static let known = Mutex<String?>(nil)

		/// The PATH of the user's interactive login shell, or the app's own when the shell does not say it in time. It is
		/// asked once: a shell can take a second to start.
		public static func path() async -> String {
			if let path = known.withLock(\.self) { return path }
			let path = await ask()
			known.withLock { $0 = path }
			return path
		}

		private static func ask() async -> String {
			let own = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
			let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
			let marker = "__omoi_path__"
			let process = Process()
			let output = Pipe()
			process.executableURL = URL(filePath: shell)
			// Between markers, since what a profile prints itself would mix with it.
			process.arguments = ["-ilc", "printf '\(marker)%s\(marker)' \"$PATH\""]
			process.standardInput = FileHandle.nullDevice
			process.standardOutput = output
			process.standardError = FileHandle.nullDevice
			guard (try? process.run()) != nil else { return own }
			let limit = Task {
				try await Task.sleep(for: .seconds(8))
				process.terminate()
			}
			defer { limit.cancel() }
			let data = await Task.detached { output.fileHandleForReading.readDataToEndOfFile() }.value
			let parts = String(decoding: data, as: UTF8.self).components(separatedBy: marker)
			guard parts.count >= 3, !parts[1].isEmpty else { return own }
			return parts[1]
		}
	}
#endif
