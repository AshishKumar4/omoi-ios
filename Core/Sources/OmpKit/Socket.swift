import CryptoKit
import Foundation
import Security

public enum LinkError: Error, Equatable {
	/// The PC said no, in its own words.
	case refused(String)
	/// The answer was not one this app understands.
	case protocolMismatch
	case disconnected
	/// The computer closed the session, or would not open it: it ended, or this client has as many open as it may.
	/// Unlike a refusal of a request, what was on its way may have arrived.
	case closed
	/// No connection came about, with the reason the system gives.
	case unreachable(String)
	/// No greeting came in the time the line was given: slow, silent for a while, or away.
	case late
}

extension LinkError: LocalizedError {
	public var errorDescription: String? {
		switch self {
		case .refused(let message): message
		case .protocolMismatch: "This app and the PC do not understand each other. Update both."
		case .disconnected: "The connection to your PC was lost."
		case .closed: "The computer closed this session, or has too many open for this app."
		case .unreachable(let reason): "Your PC did not answer. Is it on, and does omp remote run there? (\(reason))"
		case .late: "The network to your PC is slow or away. Still trying."
		}
	}
}

/// Where the PC is, and the only certificate it may show.
public struct Endpoint: Codable, Hashable, Sendable {
	public var host: String
	public var port: Int
	public var fingerprint: String

	public init(host: String, port: Int, fingerprint: String) {
		self.host = host
		self.port = port
		self.fingerprint = fingerprint
	}
}

/// How to reach the PC. Asked before every try, since a network can need work first: `misses` is the number of tries in
/// a row that got no greeting, after which the app's own tailnet mends its way (1) or starts anew (2 and more).
public typealias NetworkPath = @Sendable (_ misses: Int) async throws -> URLSessionConfiguration

/// One compressed TLS WebSocket to the PC.
struct Socket: Sendable {
	private let session: URLSession
	private let task: URLSessionWebSocketTask

	init(_ endpoint: Endpoint, configuration: URLSessionConfiguration) throws {
		var address = URLComponents()
		address.scheme = "wss"
		address.host = endpoint.host
		address.port = endpoint.port
		guard let url = address.url else { throw URLError(.badURL) }
		session = URLSession(configuration: configuration, delegate: CertificatePin(endpoint.fingerprint), delegateQueue: nil)
		task = session.webSocketTask(with: url)
		task.maximumMessageSize = 32 * 1024 * 1024
		task.resume()
	}

	func send(_ message: some Encodable) async throws { try await send(JSONEncoder().encode(message)) }

	func send(_ json: Data) async throws { try await task.send(.string(String(decoding: json, as: UTF8.self))) }

	func receive() async throws -> Data {
		switch try await task.receive() {
		case .string(let text): Data(text.utf8)
		case .data(let data): data
		@unknown default: throw LinkError.protocolMismatch
		}
	}

	/// Whether the PC answers in time.
	func answers(within seconds: Double) async -> Bool {
		// A stream, not a continuation: URLSession calls back a second time when the connection ends just then, which
		// ended the app, and not at all when it had ended before.
		let (answers, answer) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingOldest(1))
		let once: @Sendable (Bool) -> Void = {
			answer.yield($0)
			answer.finish()
		}
		task.sendPing { once($0 == nil) }
		let limit = Task {
			try await Task.sleep(for: .seconds(seconds))
			once(false)
		}
		defer { limit.cancel() }
		// Nothing when nobody waits any more, which says nothing about the connection.
		guard let isAlive = await answers.first(where: { _ in true }) else { return false }
		return isAlive
	}

	func close() {
		task.cancel(with: .goingAway, reason: nil)
		session.invalidateAndCancel()
	}
}

/// A paired PC: its socket, which the PC greeted, and the proof that this is the phone it knows.
struct PairedLink: Link {
	let pc: PairedPC
	let key: any DeviceKey
	let socket: Socket
	/// What the PC gave this connection to sign.
	let nonce: String

	/// A socket to the PC, as far as its greeting: before anything proves itself, since the PC lets a newer connection of
	/// this phone replace the older one.
	static func reach(_ pc: PairedPC, key: any DeviceKey, configuration: URLSessionConfiguration, until end: ContinuousClock.Instant) async throws -> PairedLink {
		// The app's network took all of its time, as while the user signed in.
		guard ContinuousClock.now < end else { throw LinkError.late }
		let socket = try Socket(pc.endpoint, configuration: configuration)
		do {
			let greeting = try await withTaskCancellationHandler { try await Greeting.first(from: socket, patience: ContinuousClock.now.duration(to: end)) } onCancel: { socket.close() }
			guard let nonce = greeting.nonce else { throw LinkError.protocolMismatch }
			return PairedLink(pc: pc, key: key, socket: socket, nonce: nonce)
		} catch {
			socket.close()
			throw error
		}
	}

	func open() async throws { try await socket.send(Proof(pc, key: key, nonce: nonce)) }

	func send(_ json: Data) async throws { try await socket.send(json) }
	func receive() async throws -> Data { try await socket.receive() }
	func answers(within seconds: Double) async -> Bool { await socket.answers(within: seconds) }
	func close() { socket.close() }
	/// The PC greets before anything is proved.
	var answersWhenReached: Bool { true }
}

private final class CertificatePin: NSObject, URLSessionDelegate {
	private let fingerprint: String

	init(_ fingerprint: String) { self.fingerprint = fingerprint }

	func urlSession(_: URLSession, didReceive challenge: URLAuthenticationChallenge) async -> (
		URLSession.AuthChallengeDisposition, URLCredential?
	) {
		guard let trust = challenge.protectionSpace.serverTrust,
			let certificate = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first,
			Data(SHA256.hash(data: SecCertificateCopyData(certificate) as Data)).base64URL == fingerprint
		else { return (.cancelAuthenticationChallenge, nil) }
		return (.useCredential, URLCredential(trust: trust))
	}
}
