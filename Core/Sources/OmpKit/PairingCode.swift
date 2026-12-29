import Foundation

/// What the QR code of `omp remote pair` carries.
public struct PairingCode: Hashable, Sendable {
	public let host: String
	public let port: Int
	/// SHA-256 of the PC's certificate, base64url: the only certificate the phone accepts.
	public let fingerprint: String
	public let secret: String

	public init?(_ text: String) {
		guard let link = URLComponents(string: text), link.scheme == "omp-remote", link.host() == "pair" else { return nil }
		let items = Dictionary((link.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
		guard let host = items["host"], !host.isEmpty, let port = items["port"].flatMap(Int.init), (1...65535).contains(port),
			let fingerprint = items["fp"], !fingerprint.isEmpty, let secret = items["secret"], !secret.isEmpty
		else { return nil }
		self.host = host
		self.port = port
		self.fingerprint = fingerprint
		self.secret = secret
	}
}

extension URLComponents {
	fileprivate func host() -> String? { host }
}
