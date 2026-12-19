import Crypto
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Sends the agent's words to every browser that turned notifications on.
public struct Pusher: Sendable {
    public let store: Store
    public let name: String
    /// Sends one request: URLSession on the host, a fake in tests.
    public let post: @Sendable (URLRequest) async -> Int

    public init(store: Store, name: String, post: (@Sendable (URLRequest) async -> Int)? = nil) {
        self.store = store
        self.name = name
        self.post = post ?? { request in
            let answer = try? await URLSession.shared.data(for: request)
            return (answer?.1 as? HTTPURLResponse)?.statusCode ?? 0
        }
    }

    /// Pushes `body` with the agent's name as its title. Returns how many browsers took it.
    @discardableResult
    public func push(_ body: String) async -> Int {
        let payload = try! JSONSerialization.data(withJSONObject: ["title": name, "body": Chat.excerpt(body)])
        let subject = await store.origin ?? "https://github.com/zyx-tw/agent"
        var taken = 0
        for subscription in await store.subscriptions {
            guard let url = URL(string: subscription.endpoint),
                  let encrypted = try? WebPush.encrypt(payload, for: subscription),
                  let authorization = try? WebPush.authorization(for: subscription.endpoint, key: store.pushKey, subject: subject)
            else { continue }
            var request = URLRequest(url: url, timeoutInterval: 20)
            request.httpMethod = "POST"
            request.httpBody = encrypted
            request.setValue(authorization, forHTTPHeaderField: "Authorization")
            request.setValue("aes128gcm", forHTTPHeaderField: "Content-Encoding")
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            request.setValue("86400", forHTTPHeaderField: "TTL")
            request.setValue("high", forHTTPHeaderField: "Urgency")
            let status = await post(request)
            switch status {
            case 200..<300: taken += 1
            // The browser dropped the subscription: it is gone for good.
            case 404, 410: try? await store.unsubscribe(endpoint: subscription.endpoint)
            default: FileHandle.standardError.write(Data("push: \(url.host ?? "") answered \(status)\n".utf8))
            }
        }
        return taken
    }
}
