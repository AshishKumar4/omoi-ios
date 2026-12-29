import Foundation
import Network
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
	private var node: TailscaleNode?
	private var starting: Task<URLSessionConfiguration, any Error>?

	private static var logger: (any LogSink)? {
		#if DEBUG
			ProcessInfo.processInfo.environment["OMP_LOG"] == nil ? nil : Console()
		#else
			nil
		#endif
	}

	private func log(_ text: String) {
		#if DEBUG
			print("[tailnet] \(text)")
		#endif
	}

	public init(name: String, askToJoin: @escaping @Sendable (URL?) async -> Void) {
		self.name = name
		self.askToJoin = askToJoin
	}

	/// Tailscale addresses are the ones only this can reach.
	public static func reaches(_ host: String) -> Bool {
		guard let address = IPv4Address(host) else { return host.hasSuffix(".ts.net") }
		return address.rawValue[0] == 100 && address.rawValue[1] & 0xC0 == 64
	}

	/// A configuration whose connections go through the network, joined first if need be.
	public func configuration() async throws -> URLSessionConfiguration {
		if let starting { return try await starting.value }
		let task = Task { try await join() }
		starting = task
		defer { starting = nil }
		return try await task.value
	}

	/// Leaves the network and forgets the key of this phone on it.
	public func leave() async {
		try? await close()
		try? FileManager.default.removeItem(at: Self.folder)
	}

	private func close() async throws {
		defer { node = nil }
		guard let node else { return }
		try await node.close()
	}

	private func join() async throws -> URLSessionConfiguration {
		// iOS takes the local proxy away while the app sleeps, and it does not come back: start again then.
		if let node {
			let answers = try await isAnswering(node.loopback())
			log("the proxy answers: \(answers)")
			if answers { return try await session(through: node) }
			try? await close()
		}
		var folder = Self.folder
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		var values = URLResourceValues()
		values.isExcludedFromBackup = true
		try folder.setResourceValues(values)
		let node = try TailscaleNode(
			config: Configuration(hostName: name, path: folder.path(percentEncoded: false), authKey: nil, controlURL: kDefaultControlURL),
			logger: Self.logger)
		self.node = node

		var asked: String?
		let start = ContinuousClock.now
		var last = ""
		while true {
			try Task.checkCancellation()
			let status = try JSONDecoder().decode(Status.self, from: await node.statusJSON())
			if status.BackendState != last { log("\(status.BackendState) after \(ContinuousClock.now - start)") }
			last = status.BackendState
			if status.BackendState == "Running" { break }
			if asked == nil, ContinuousClock.now - start > Self.patience { throw Failure.tooSlow(status.BackendState) }
			if let link = status.AuthURL, !link.isEmpty, link != asked, let url = URL(string: link) {
				asked = link
				await askToJoin(url)
			}
			try await Task.sleep(for: .milliseconds(asked == nil ? 50 : 500))
		}
		if asked != nil { await askToJoin(nil) }
		return try await session(through: node)
	}

	private func session(through node: TailscaleNode) async throws -> URLSessionConfiguration {
		let configuration = URLSessionConfiguration.ephemeral
		let proxy = try await configuration.proxyVia(node)
		log("proxy at \(proxy.address)")
		return configuration
	}

	private func isAnswering(_ proxy: TailscaleNode.LoopbackConfig) async -> Bool {
		guard let ip = proxy.ip, let port = proxy.port.flatMap({ NWEndpoint.Port(rawValue: UInt16($0)) }) else { return false }
		let connection = NWConnection(host: NWEndpoint.Host(ip), port: port, using: .tcp)
		defer { connection.cancel() }
		return await withCheckedContinuation { answer in
			let once = Once { answer.resume(returning: $0) }
			connection.stateUpdateHandler = { state in
				switch state {
				case .ready: once(true)
				case .failed, .waiting, .cancelled: once(false)
				default: break
				}
			}
			connection.start(queue: .global())
		}
	}
}

/// Passes on the first call only.
private final class Once: @unchecked Sendable {
	private let lock = NSLock()
	private var action: (@Sendable (Bool) -> Void)?

	init(_ action: @escaping @Sendable (Bool) -> Void) { self.action = action }

	func callAsFunction(_ value: Bool) {
		lock.lock()
		let action = action
		self.action = nil
		lock.unlock()
		action?(value)
	}
}

#if DEBUG
	/// Tailscale's own log, on the console the app was started from.
	private struct Console: LogSink {
		let logFileHandle: Int32? = STDOUT_FILENO
		func log(_ message: String) { print("[tailscale] \(message)") }
	}
#endif
