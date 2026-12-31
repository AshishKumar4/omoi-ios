import Foundation
import Network
import Synchronization
import TailscaleKit

/// This app's own place on the user's Tailscale network. It needs no Tailscale app, and no other traffic goes through it.
public actor Tailnet {
	public enum Failure: LocalizedError {
		case tooSlow(String)
		public var errorDescription: String? {
			switch self {
			case .tooSlow(let state): "Tailscale did not connect (\(state)). Check this iPhone's internet connection and try again."
			}
		}
	}

	private struct Status: Decodable {
		var BackendState: String
		var AuthURL: String?
	}

	/// How long Tailscale may take when it does not wait for the user.
	private static let patience: Duration = .seconds(25)
	private static let folder = URL.applicationSupportDirectory.appending(path: "tailscale", directoryHint: .isDirectory)
	private let name: String
	/// Where the user lets this phone in, or nil once that is done.
	private let askToJoin: @Sendable (URL?) async -> Void
	/// Where each step on the way to the PC is told, with how long it took.
	private let note: (@Sendable (String) -> Void)?
	private var node: TailscaleNode?
	private var starting: Start?
	/// The page the user was asked to open and has not finished.
	private var page: URL?
	/// Since when no try came through: the first of those that follow each other.
	private var unanswered = ContinuousClock.now
	/// The node started anew for tries that went unanswered, and no try came through since: another start would not
	/// reach the PC either.
	private var restarted = false
	/// Only after this long without an answer the node starts anew, for good reason the last thing tried: on a plane's
	/// line it needed 20 s to run again, mostly, and the tries it ended were often about to come through.
	private static let restartsAfter = Duration.seconds(60)

	/// Every line of Tailscale's own log on the console, in a debug build started with OMP_LOG.
	private static var console: Bool {
		#if DEBUG
			ProcessInfo.processInfo.environment["OMP_LOG"] != nil
		#else
			false
		#endif
	}

	private func log(_ text: String) {
		note?("net \(text)")
		#if DEBUG
			print("[tailnet] \(text)")
		#endif
	}

	public init(name: String, note: (@Sendable (String) -> Void)? = nil, askToJoin: @escaping @Sendable (URL?) async -> Void) {
		self.name = name
		self.note = note
		self.askToJoin = askToJoin
	}

	/// Tailscale addresses are the ones only this can reach.
	public static func reaches(_ host: String) -> Bool {
		guard let address = IPv4Address(host) else { return host.hasSuffix(".ts.net") }
		return address.rawValue[0] == 100 && address.rawValue[1] & 0xC0 == 64
	}

	/// A configuration whose connections go through the network, joined first if need be, for a try after `misses`
	/// tries in a row that got no answer. After a miss the way to the PC is mended, unless the PC answered, is offline, or
	/// had too little time to answer; when repairs bring no answer for long, the node starts anew, once until a try with
	/// no miss before it.
	public func configuration(misses: Int = 0) async throws -> URLSessionConfiguration {
		while let start = starting {
			// A start under way is joined, whatever it is for.
			if start.arrive() { return try await wait(for: start) }
			// Every try that waited gave it up: it settles before anything starts anew.
			_ = try? await start.task.value
			if starting === start { starting = nil }
			try Task.checkCancellation()
		}
		let start = Start(Task { try await join(misses: misses) })
		starting = start
		return try await wait(for: start)
	}

	private func wait(for start: Start) async throws -> URLSessionConfiguration {
		defer { if starting === start { starting = nil } }
		// A try is cancelled when another one came through: what it started must not undo that one's way.
		return try await withTaskCancellationHandler { try await start.task.value } onCancel: { start.depart() }
	}

	/// The app is in front again: a sign-in that is not through shows its page again.
	public func resume() async {
		if let page { await askToJoin(page) }
	}

	/// Leaves the network and forgets the key of this phone on it.
	public func leave() async {
		starting?.task.cancel()
		_ = try? await starting?.task.value
		await ask(nil)
		try? await close()
		try? FileManager.default.removeItem(at: Self.folder)
	}

	private func close() async throws {
		defer { node = nil }
		guard let node else { return }
		try await node.close()
	}

	private func ask(_ page: URL?) async {
		guard page != self.page else { return }
		self.page = page
		await askToJoin(page)
	}

	private func status(of node: TailscaleNode) async throws -> Status {
		try JSONDecoder().decode(Status.self, from: await node.statusJSON())
	}

	private func join(misses: Int) async throws -> URLSessionConfiguration {
		if misses == 0 { (unanswered, restarted) = (.now, false) }
		if let node {
			// A node that runs stays, also through the app's sleep. Any other starts anew: after a sleep it may wait for a
			// change of the network it can no longer see, and only a start asks the user for a new key.
			let running = (try? await status(of: node))?.BackendState == "Running"
			// After a miss the way to the PC is mended, once it is time (`mend`). A start anew is left when repairs brought
			// nothing for long; a PC out of reach for another reason is not reached by starting again and again.
			var exhausted = false
			if running, misses > 0 {
				try Task.checkCancellation()
				exhausted = try await node.mend() == .repairedAgain && !restarted && unanswered.duration(to: .now) > Self.restartsAfter
			}
			if !running || exhausted {
				await ask(nil)
				// The node goes with every connection through it.
				try Task.checkCancellation()
				if exhausted {
					restarted = true
					log("restart misses=\(misses)")
				}
				try? await close()
			}
		}
		let node = try node ?? start()
		self.node = node

		let began = ContinuousClock.now
		var last = ""
		while true {
			try Task.checkCancellation()
			let status = try await status(of: node)
			if status.BackendState != last { log("state \(status.BackendState) ms=\(Int((ContinuousClock.now - began) / .milliseconds(1)))") }
			last = status.BackendState
			if status.BackendState == "Running" { break }
			if page == nil, ContinuousClock.now - began > Self.patience { throw Failure.tooSlow(status.BackendState) }
			if let link = status.AuthURL, let url = URL(string: link) { await ask(url) }
			if page == nil {
				try await Task.sleep(for: .milliseconds(50))
			} else {
				// Asking for the proxy makes the node look at the network, which it no longer does by itself after a sleep:
				// the user may be without one while they sign in, and get it back.
				_ = try? await node.proxy()
				try await Task.sleep(for: .seconds(1))
			}
		}
		await ask(nil)
		let configuration = URLSessionConfiguration.ephemeral
		// Asked for each time: iOS takes the proxy away while the app sleeps, and the node then opens another.
		configuration.proxyConfigurations = [try await node.proxy()]
		return configuration
	}

	private func start() throws -> TailscaleNode {
		var folder = Self.folder
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		var values = URLResourceValues()
		values.isExcludedFromBackup = true
		try folder.setResourceValues(values)
		return try TailscaleNode(
			config: Configuration(hostName: name, path: folder.path(percentEncoded: false), authKey: nil, controlURL: kDefaultControlURL),
			logger: note == nil && !Self.console ? nil : TailscaleLog(note: note, console: Self.console))
	}
}

/// A start under way for the try that began it, and the tries that wait for it: it is given up for good the moment none
/// waits any more.
private final class Start: Sendable {
	let task: Task<URLSessionConfiguration, any Error>
	/// How many tries wait for it; none once they gave it up.
	private let waiters = Mutex<Int?>(1)

	init(_ task: Task<URLSessionConfiguration, any Error>) { self.task = task }

	/// Another try waits for it; false when it was given up.
	func arrive() -> Bool {
		waiters.withLock { waiters in
			guard let count = waiters else { return false }
			waiters = count + 1
			return true
		}
	}

	/// A try that waited was cancelled.
	func depart() {
		let abandoned = waiters.withLock { waiters in
			guard let count = waiters else { return false }
			waiters = count > 1 ? count - 1 : nil
			return waiters == nil
		}
		if abandoned { task.cancel() }
	}
}

/// Tailscale's own log: its proxy's lines, of how each connection through it went, to `note`; with `console`, every line
/// on the console the app was started from.
private final class TailscaleLog: LogSink {
	let logFileHandle: Int32?
	private let pipe = Pipe()
	private let console: Bool

	init(note: (@Sendable (String) -> Void)?, console: Bool) {
		self.console = console
		logFileHandle = pipe.fileHandleForWriting.fileDescriptor
		let lines = Lines()
		pipe.fileHandleForReading.readabilityHandler = { handle in
			let data = handle.availableData
			guard !data.isEmpty else {
				handle.readabilityHandler = nil
				return
			}
			for line in lines.finished(by: data) {
				if console { print("[tailscale] \(line)") }
				if line.hasPrefix("proxy: ") { note?("net \(line.dropFirst("proxy: ".count))") }
			}
		}
	}

	func log(_ message: String) {
		if console { print("[tailscale] \(message)") }
	}
}

/// A log read in pieces, as lines: a piece can end in the middle of one, also in the middle of a character.
private final class Lines: Sendable {
	private let unfinished = Mutex(Data())

	/// The lines `piece` finishes.
	func finished(by piece: Data) -> [String] {
		unfinished.withLock { unfinished in
			unfinished.append(piece)
			var lines: [String] = []
			while let end = unfinished.firstIndex(of: UInt8(ascii: "\n")) {
				lines.append(String(decoding: unfinished[unfinished.startIndex..<end], as: UTF8.self))
				unfinished.removeSubrange(unfinished.startIndex...end)
			}
			return lines
		}
	}
}
