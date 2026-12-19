import Foundation
import Testing
@testable import AgentKit

@Suite struct SignInTests {
    private let ready = Data(#"{"hasCompletedOnboarding": true, "projects": {"/home/a": {"hasTrustDialogAccepted": true}}}"#.utf8)
    private func status(_ json: String) -> Data { Data(json.utf8) }

    @Test func aHostSignedInSetUpAndTrustedIsReady() {
        #expect(SignIn.missing(status: status(#"{"loggedIn": true, "email": "a@example.com"}"#), settings: ready, folder: "/home/a", email: "A@example.com") == nil)
        #expect(SignIn.missing(status: status(#"{"loggedIn": true}"#), settings: ready, folder: "/home/a", email: nil) == nil)
    }

    @Test func eachMissingStepSaysWhatToRun() {
        #expect(SignIn.missing(status: status(#"{"loggedIn": false}"#), settings: ready, folder: "/home/a", email: nil)?.contains("not signed in") == true)
        #expect(SignIn.missing(status: status("not json"), settings: ready, folder: "/home/a", email: nil) != nil)
        #expect(SignIn.missing(status: status(#"{"loggedIn": true, "email": "b@example.com"}"#), settings: ready, folder: "/home/a", email: "a@example.com")?.contains("b@example.com") == true)
        #expect(SignIn.missing(status: status(#"{"loggedIn": true}"#), settings: nil, folder: "/home/a", email: nil)?.contains("first-run") == true)
        let untrusted = Data(#"{"hasCompletedOnboarding": true, "projects": {}}"#.utf8)
        #expect(SignIn.missing(status: status(#"{"loggedIn": true}"#), settings: untrusted, folder: "/home/a", email: nil)?.contains("trust") == true)
    }
}
