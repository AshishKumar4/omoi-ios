import Foundation
import Security

/// The pairing, kept in this phone's keychain only: not in backups, and readable while the phone is unlocked.
public enum Vault {
	private struct Pairing: Codable {
		var pc: PairedPC
		var key: Data
	}

	private static var query: [String: Any] {
		[
			kSecClass as String: kSecClassGenericPassword,
			kSecAttrService as String: "omp-remote",
			kSecAttrAccount as String: "pairing",
		]
	}

	public static func load() throws -> (pc: PairedPC, key: EnclaveKey)? {
		var item: CFTypeRef?
		let status = SecItemCopyMatching(query.merging([kSecReturnData as String: true]) { $1 } as CFDictionary, &item)
		if status == errSecItemNotFound { return nil }
		guard status == errSecSuccess, let data = item as? Data else { throw KeychainError(status: status) }
		let pairing = try JSONDecoder().decode(Pairing.self, from: data)
		return (pairing.pc, try EnclaveKey(stored: pairing.key))
	}

	public static func save(_ pc: PairedPC, key: EnclaveKey) throws {
		try clear()
		let attributes: [String: Any] = [
			kSecValueData as String: try JSONEncoder().encode(Pairing(pc: pc, key: key.stored)),
			kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
		]
		let status = SecItemAdd(query.merging(attributes) { $1 } as CFDictionary, nil)
		guard status == errSecSuccess else { throw KeychainError(status: status) }
	}

	public static func clear() throws {
		let status = SecItemDelete(query as CFDictionary)
		guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
	}
}

public struct KeychainError: LocalizedError {
	let status: OSStatus
	public var errorDescription: String? {
		"The keychain failed: \(SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)")"
	}
}
