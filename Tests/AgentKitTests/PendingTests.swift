import Foundation
import Testing
@testable import AgentKit

private let before = [
    RemoteMessage(id: "u1", role: .user, text: "早安"),
    RemoteMessage(id: "a1", role: .assistant, text: "早"),
]

@Test func aSentMessageShowsUntilTheConversationHoldsItsOwnId() {
    let one = Pending(id: "p", text: "幫我看一下", pictures: 1)
    #expect(Pending.waiting([one], in: before) == [one])
    #expect(one.rows.map(\.id) == ["p.p0", "p"])
    let held = before + [RemoteMessage(id: "p.0", role: .user, text: "", image: true), RemoteMessage(id: "p.1", role: .user, text: "幫我看一下")]
    #expect(Pending.waiting([one], in: held).isEmpty)
}

@Test func anotherRowOfThePersonsNeverStandsForIt() {
    // A retry agentd sent under another account, or a message from another client: a new row, not this one.
    let one = Pending(id: "p", text: "現在各個工作進度都怎麼樣了", pictures: 0, state: .sent)
    let other = before + [RemoteMessage(id: "r", role: .user, text: "現在各個工作進度都怎麼樣了")]
    #expect(Pending.waiting([one], in: other) == [one])
}

@Test func eachOfSeveralGoesWithItsOwnRow() {
    let first = Pending(id: "p1", text: "一", pictures: 0, state: .sent)
    let second = Pending(id: "p2", text: "二", pictures: 0)
    #expect(Pending.waiting([first, second], in: before + [RemoteMessage(id: "p2", role: .user, text: "二")]) == [first])
    #expect(Pending.waiting([first, second], in: before + [RemoteMessage(id: "P1", role: .user, text: "一"), RemoteMessage(id: "p2", role: .user, text: "二")]).isEmpty)
}

@Test func aFailedOneStaysUntilTheConversationShowsItWent() {
    let failed = Pending(id: "p", text: "一", pictures: 0, state: .failed)
    #expect(Pending.waiting([failed], in: before) == [failed])
    // Its answer was lost on the way back, yet agentd took it: the row with its id ends the wait.
    #expect(Pending.waiting([failed], in: before + [RemoteMessage(id: "p", role: .user, text: "一")]).isEmpty)
}

@Test func aSlashCommandGoesOnceTaken() {
    #expect(Pending.waiting([Pending(id: "c", text: "/model", pictures: 0, state: .sent)], in: before).isEmpty)
    let going = Pending(id: "c", text: "/model", pictures: 0)
    #expect(Pending.waiting([going], in: before) == [going])
}

@Test func itsPicturesAreTheRowsWithItsId() {
    let one = Pending(id: "p", text: "看", pictures: 2)
    #expect(one.held(in: before).isEmpty)
    let held = before + [RemoteMessage(id: "x.0", role: .user, text: "", image: true),
                         RemoteMessage(id: "p.0", role: .user, text: "", image: true),
                         RemoteMessage(id: "p.1", role: .user, text: "", image: true),
                         RemoteMessage(id: "p.2", role: .user, text: "看")]
    #expect(one.held(in: held) == ["p.0", "p.1"])
}

@Test func aNewIdIsAUuidInLowerCase() {
    let id = Pending(text: "x", pictures: 0).id
    #expect(UUID(uuidString: id) != nil && id == id.lowercased())
}
