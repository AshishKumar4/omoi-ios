import CryptoKit
import Foundation
import Security

/// This phone's identity. The private half never leaves the Secure Enclave.
public protocol DeviceKey: Sendable {
	/// Uncompressed P-256 point.
	var publicKey: Data { get }
	/// Raw `r || s` over the SHA-256 of `message`.
	func sign(_ message: Data) throws -> Data
}

public struct EnclaveKey: DeviceKey {
	private let key: SecureEnclave.P256.Signing.PrivateKey

	/// A new key, or the one `stored` stands for: the Enclave's own wrapping of it, useless on another device.
	public init(stored: Data? = nil) throws {
		if let stored {
			key = try .init(dataRepresentation: stored)
		} else {
			var error: Unmanaged<CFError>?
			guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .privateKeyUsage, &error)
			else { throw error!.takeRetainedValue() }
			key = try .init(accessControl: access)
		}
	}

	public var stored: Data { key.dataRepresentation }
	public var publicKey: Data { key.publicKey.x963Representation }
	public func sign(_ message: Data) throws -> Data { try key.signature(for: message).rawRepresentation }
}

extension Data {
	var base64URL: String {
		base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
	}

	init?(base64URL text: String) {
		let padded = text.replacing("-", with: "+").replacing("_", with: "/")
		self.init(base64Encoded: padded + String(repeating: "=", count: (4 - padded.count % 4) % 4))
	}
}
