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
	/// The page the user was asked to open and has not finished.
	private var page: URL?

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

	/// The app is in front again: a sign-in that is not through shows its page again.
	public func resume() async {
		if let page { await askToJoin(page) }
	}

	/// Leaves the network and forgets the key of this phone on it.
	public func leave() async {
		starting?.cancel()
		_ = try? await starting?.value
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

	private func join() async throws -> URLSessionConfiguration {
		// A node that runs stays, also through the app's sleep. Any other starts anew: after a sleep it may wait for a
		// change of the network it can no longer see, and only a start asks the user for a new key.
		if let node, (try? await status(of: node))?.BackendState != "Running" {
			await ask(nil)
			try? await close()
		}
		let node = try node ?? start()
		self.node = node

		let began = ContinuousClock.now
		var last = ""
		while true {
			try Task.checkCancellation()
			let status = try await status(of: node)
			if status.BackendState != last { log("\(status.BackendState) after \(ContinuousClock.now - began)") }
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
			logger: Self.logger)
	}
}

#if DEBUG
	/// Tailscale's own log, on the console the app was started from.
	private struct Console: LogSink {
		let logFileHandle: Int32? = STDOUT_FILENO
		func log(_ message: String) { print("[tailscale] \(message)") }
	}
#endif
