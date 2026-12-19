import Crypto
import Foundation

/// Web Push for the chat page: the message encryption of RFC 8291 (aes128gcm) and the server key of RFC 8292 (VAPID).
/// The browser's push service carries the bytes; only the browser that subscribed can read them.
public enum WebPush {
    /// One browser's subscription, as `PushSubscription.toJSON()` gives it.
    public struct Subscription: Codable, Equatable, Sendable {
        public struct Keys: Codable, Equatable, Sendable {
            public let p256dh: String
            public let auth: String
            public init(p256dh: String, auth: String) {
                self.p256dh = p256dh
                self.auth = auth
            }
        }

        public let endpoint: String
        public let keys: Keys

        public init(endpoint: String, keys: Keys) {
            self.endpoint = endpoint
            self.keys = keys
        }

        /// Only an https endpoint with keys of the right size: a page cannot point the host at a plain address.
        public var valid: Bool {
            guard let url = URL(string: endpoint), url.scheme == "https", url.host?.isEmpty == false,
                  endpoint.utf8.count <= 2048,
                  Base64URL.decode(keys.p256dh)?.count == 65, Base64URL.decode(keys.auth)?.count == 16 else { return false }
            return true
        }
    }

    public enum Failure: Error, Equatable {
        case badKeys
    }

    /// The body of one push: `plaintext` encrypted for the browser that holds `subscription`. `sender` and `salt` are
    /// fresh for each push; a test passes fixed ones.
    public static func encrypt(
        _ plaintext: Data, for subscription: Subscription,
        sender: P256.KeyAgreement.PrivateKey = .init(), salt: Data = random(16)
    ) throws -> Data {
        guard let uaPublic = Base64URL.decode(subscription.keys.p256dh), let auth = Base64URL.decode(subscription.keys.auth),
              let ua = try? P256.KeyAgreement.PublicKey(x963Representation: uaPublic) else { throw Failure.badKeys }
        let asPublic = sender.publicKey.x963Representation
        let shared = try sender.sharedSecretFromKeyAgreement(with: ua)
        let ecdh = shared.withUnsafeBytes { Data($0) }
        // RFC 8291 section 3.4: the key comes from the shared secret, salted with the browser's auth secret.
        let prkKey = HKDF<SHA256>.extract(inputKeyMaterial: SymmetricKey(data: ecdh), salt: auth)
        let ikm = HKDF<SHA256>.expand(
            pseudoRandomKey: prkKey, info: Data("WebPush: info\0".utf8) + uaPublic + asPublic, outputByteCount: 32)
        let prk = HKDF<SHA256>.extract(inputKeyMaterial: ikm, salt: salt)
        let cek = HKDF<SHA256>.expand(pseudoRandomKey: prk, info: Data("Content-Encoding: aes128gcm\0".utf8), outputByteCount: 16)
        let nonce = HKDF<SHA256>.expand(pseudoRandomKey: prk, info: Data("Content-Encoding: nonce\0".utf8), outputByteCount: 12)
        // One record, so it ends with the last-record delimiter 2.
        let sealed = try AES.GCM.seal(
            plaintext + Data([2]), using: cek, nonce: AES.GCM.Nonce(data: nonce.withUnsafeBytes { Data($0) }))
        var body = salt
        body.append(contentsOf: [0, 0, 0x10, 0]) // record size 4096
        body.append(UInt8(asPublic.count))
        body.append(asPublic)
        body.append(sealed.ciphertext)
        body.append(sealed.tag)
        return body
    }

    /// The `Authorization` header for a push to `endpoint`, signed with the host's key (RFC 8292). `subject` is the
    /// contact the push service may use: the chat page's own address.
    public static func authorization(
        for endpoint: String, key: P256.Signing.PrivateKey, subject: String, now: Date = Date()
    ) throws -> String {
        guard let url = URL(string: endpoint), let scheme = url.scheme, let host = url.host else { throw Failure.badKeys }
        let audience = "\(scheme)://\(host)" + (url.port.map { ":\($0)" } ?? "")
        let header = Base64URL.encode(Data(#"{"typ":"JWT","alg":"ES256"}"#.utf8))
        let claims: [String: Any] = ["aud": audience, "exp": Int(now.timeIntervalSince1970) + 12 * 3600, "sub": subject]
        let payload = Base64URL.encode(try JSONSerialization.data(withJSONObject: claims, options: [.sortedKeys]))
        let input = "\(header).\(payload)"
        let signature = try key.signature(for: Data(input.utf8)).rawRepresentation
        return "vapid t=\(input).\(Base64URL.encode(signature)), k=\(Base64URL.encode(key.publicKey.x963Representation))"
    }

    public static func random(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) })
    }
}

/// Base64 for URLs, without padding, as Web Push and JWT write it.
public enum Base64URL {
    public static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func decode(_ text: String) -> Data? {
        var base = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base.count % 4 != 0 { base.append("=") }
        return Data(base64Encoded: base)
    }
}
