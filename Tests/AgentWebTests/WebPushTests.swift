import Crypto
import Foundation
import Testing
@testable import AgentWeb

@Suite struct WebPushTests {
    /// RFC 8291 appendix A: the same keys and salt give the same bytes.
    @Test func encryptsLikeTheRFC() throws {
        let sender = try P256.KeyAgreement.PrivateKey(rawRepresentation: Base64URL.decode("yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw")!)
        let subscription = WebPush.Subscription(
            endpoint: "https://push.example.net/push/JzLQ3raZJfFBR0aqvOMsLrt54w4rJUsV",
            keys: .init(
                p256dh: "BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4",
                auth: "BTBZMqHH6r4Tts7J_aSIgg"))
        let body = try WebPush.encrypt(
            Data("When I grow up, I want to be a watermelon".utf8), for: subscription, sender: sender,
            salt: Base64URL.decode("DGv6ra1nlYgDCS1FRnbzlw")!)
        #expect(Base64URL.encode(body) == "DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A_yl95bQpu6cVPTpK4Mqgkf1CXztLVBSt2Ks3oZwbuwXPXLWyouBWLVWGNWQexSgSxsj_Qulcy4a-fN")
    }

    /// The browser's side of RFC 8291 opens what the host sealed.
    @Test func theBrowserCanOpenIt() throws {
        let browser = P256.KeyAgreement.PrivateKey()
        let auth = WebPush.random(16)
        let subscription = WebPush.Subscription(
            endpoint: "https://push.example.net/x",
            keys: .init(p256dh: Base64URL.encode(browser.publicKey.x963Representation), auth: Base64URL.encode(auth)))
        let words = Data(#"{"title":"Mochi","body":"Done."}"#.utf8)
        let body = try WebPush.encrypt(words, for: subscription)

        let salt = body.prefix(16)
        let idlen = Int(body[body.startIndex + 20])
        let asPublic = body.dropFirst(21).prefix(idlen)
        let cipher = body.dropFirst(21 + idlen)
        let shared = try browser.sharedSecretFromKeyAgreement(with: .init(x963Representation: asPublic))
        let prkKey = HKDF<SHA256>.extract(inputKeyMaterial: SymmetricKey(data: shared.withUnsafeBytes { Data($0) }), salt: auth)
        let ikm = HKDF<SHA256>.expand(
            pseudoRandomKey: prkKey,
            info: Data("WebPush: info\0".utf8) + browser.publicKey.x963Representation + asPublic, outputByteCount: 32)
        let prk = HKDF<SHA256>.extract(inputKeyMaterial: ikm, salt: Data(salt))
        let cek = HKDF<SHA256>.expand(pseudoRandomKey: prk, info: Data("Content-Encoding: aes128gcm\0".utf8), outputByteCount: 16)
        let nonce = HKDF<SHA256>.expand(pseudoRandomKey: prk, info: Data("Content-Encoding: nonce\0".utf8), outputByteCount: 12)
        let box = try AES.GCM.SealedBox(
            nonce: .init(data: nonce.withUnsafeBytes { Data($0) }), ciphertext: cipher.dropLast(16), tag: cipher.suffix(16))
        let opened = try AES.GCM.open(box, using: cek)
        #expect(opened == words + Data([2]))
    }

    /// The JWT verifies with the key the page subscribed with, names the push service and lives 12 hours.
    @Test func signsTheServerKey() throws {
        let key = P256.Signing.PrivateKey()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let header = try WebPush.authorization(
            for: "https://web.push.apple.com/QGx3", key: key, subject: "https://chat.example.com", now: now)
        let parts = header.split(separator: " ")
        #expect(parts[0] == "vapid")
        let token = String(parts[1].dropFirst(2).dropLast())
        let k = String(parts[2].dropFirst(2))
        #expect(k == Base64URL.encode(key.publicKey.x963Representation))
        let pieces = token.split(separator: ".").map(String.init)
        #expect(pieces.count == 3)
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: Base64URL.decode(pieces[2])!)
        #expect(key.publicKey.isValidSignature(signature, for: Data("\(pieces[0]).\(pieces[1])".utf8)))
        let claims = try JSONSerialization.jsonObject(with: Base64URL.decode(pieces[1])!) as! [String: Any]
        #expect(claims["aud"] as? String == "https://web.push.apple.com")
        #expect(claims["sub"] as? String == "https://chat.example.com")
        #expect(claims["exp"] as? Int == 1_800_000_000 + 12 * 3600)
    }

    @Test func refusesAPlainEndpoint() {
        let keys = WebPush.Subscription.Keys(p256dh: Base64URL.encode(P256.KeyAgreement.PrivateKey().publicKey.x963Representation),
                                             auth: Base64URL.encode(WebPush.random(16)))
        #expect(WebPush.Subscription(endpoint: "https://web.push.apple.com/a", keys: keys).valid)
        #expect(!WebPush.Subscription(endpoint: "http://127.0.0.1:8790/a", keys: keys).valid)
        #expect(!WebPush.Subscription(endpoint: "https://web.push.apple.com/a", keys: .init(p256dh: "AAAA", auth: keys.auth)).valid)
    }
}
