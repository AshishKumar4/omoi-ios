import CryptoKit
import Foundation

/// A PC this phone is paired with.
public struct PairedPC: Codable, Hashable, Sendable {
	public var endpoint: Endpoint
	/// The id the PC gave this phone.
	public var device: String
	public var name: String

	public init(endpoint: Endpoint, device: String, name: String) {
		self.endpoint = endpoint
		self.device = device
		self.name = name
	}
}

/// What the PC says before a connection is let in.
struct Greeting: Decodable {
	var t: String
	var nonce: String?
	var name: String?
	var code: String?
	var device: String?
	var message: String?

	/// The PC speaks first, and at once: one that says nothing in `patience` is not reached this time. That says
	/// nothing yet of the PC: on a slow line, or one silent for some seconds, it is the line.
	static func first(from socket: Socket, patience: Duration = .seconds(12)) async throws -> Greeting {
		let start = ContinuousClock.now
		let limit = Task {
			try await Task.sleep(for: patience)
			socket.close()
		}
		defer { limit.cancel() }
		do { return try await next("hello", from: socket) } catch let error as LinkError { throw error } catch {
			if start.duration(to: .now) >= patience { throw LinkError.late }
			throw LinkError.unreachable(error.localizedDescription)
		}
	}

	/// The next message, which has to be a `kind`.
	static func next(_ kind: String, from socket: Socket) async throws -> Greeting {
		let greeting = try JSONDecoder().decode(Greeting.self, from: await socket.receive())
		if greeting.t == "error" { throw LinkError.refused(greeting.message ?? "The PC refused the connection.") }
		guard greeting.t == kind else { throw LinkError.protocolMismatch }
		return greeting
	}
}

struct Proof: Encodable {
	let t = "auth"
	let device: String
	let sig: String

	/// Signs this connection's nonce, for this PC only.
	init(_ pc: PairedPC, key: some DeviceKey, nonce: String) throws {
		device = pc.device
		sig = try key.sign(Data("omp-remote-connect-v1\n\(pc.endpoint.fingerprint)\n\(nonce)".utf8)).base64URL
	}
}

public enum PairingStep: Hashable, Sendable {
	/// Getting onto the network the PC is on.
	case joining
	case connecting
	/// Both screens show these six digits, and the PC's user confirms that they match.
	case compare(String)
}

private struct PairRequest: Encodable {
	let t = "pair"
	let name: String
	let key: String
	let proof: String
}

/// Pairs this phone.
public func pair(
	_ code: PairingCode, as name: String, key: some DeviceKey, network: NetworkPath = { _ in .ephemeral },
	progress: @Sendable (PairingStep) async -> Void
) async throws -> PairedPC {
	guard let secret = Data(base64URL: code.secret) else { throw LinkError.protocolMismatch }
	let endpoint = Endpoint(host: code.host, port: code.port, fingerprint: code.fingerprint)
	await progress(.joining)
	let configuration = try await network(0)
	await progress(.connecting)
	let socket = try Socket(endpoint, configuration: configuration)
	defer { socket.close() }
	guard let nonce = try await Greeting.first(from: socket).nonce else { throw LinkError.protocolMismatch }
	let publicKey = key.publicKey.base64URL
	let payload = Data("omp-remote-pair-v1\n\(code.fingerprint)\n\(nonce)\n\(publicKey)".utf8)
	let proof = Data(HMAC<SHA256>.authenticationCode(for: payload, using: SymmetricKey(data: secret))).base64URL
	try await socket.send(PairRequest(name: name, key: publicKey, proof: proof))
	guard let digits = try await Greeting.next("code", from: socket).code else { throw LinkError.protocolMismatch }
	await progress(.compare(digits))
	let paired = try await Greeting.next("paired", from: socket)
	guard let device = paired.device else { throw LinkError.protocolMismatch }
	return PairedPC(endpoint: endpoint, device: device, name: paired.name ?? code.host)
}
