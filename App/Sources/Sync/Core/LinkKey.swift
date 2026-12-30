import CryptoKit
import Foundation

/// This device's half of the direct link. The public half lies in Immich, where only the person's devices can write; the other
/// never leaves the Keychain.
nonisolated enum LinkKey {
    static let own: (publicKey: Data, privateKey: Curve25519.KeyAgreement.PrivateKey) = {
        let account = "direct-link"
        if let known = try? Keychain.value(for: account), let raw = Data(base64Encoded: known), let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: raw) {
            return (key.publicKey.rawRepresentation, key)
        }
        let key = Curve25519.KeyAgreement.PrivateKey()
        try? Keychain.set(key.rawRepresentation.base64EncodedString(), for: account)
        return (key.publicKey.rawRepresentation, key)
    }()

    /// The secret both devices can work out, and nobody else.
    static func shared(with other: Data) -> SymmetricKey? {
        guard let key = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: other), let secret = try? own.privateKey.sharedSecretFromKeyAgreement(with: key) else { return nil }
        return secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data("LightCraft direct link".utf8), sharedInfo: Data(), outputByteCount: 32)
    }
}
