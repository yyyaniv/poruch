import Foundation
import Testing
@testable import PoruchCore

@Test func endedSessionCannotResumeFromDelayedEvents() {
    var guardState = SessionGuard()
    let received1 = guardState.receive(Signal("started", revision: 1))
    #expect(received1)
    let received2 = guardState.receive(Signal("shareStarted", epoch: 1, revision: 2))
    #expect(received2)
    guardState.end()
    let received3 = guardState.receive(Signal("shareStarted", epoch: 2, revision: 3))
    #expect(!received3)
    #expect(!guardState.sharing)
    #expect(!guardState.conversationStarted)
}

@Test func previousShareCannotStopNewShare() {
    var state = SessionGuard()
    state.receive(Signal("started", revision: 1))
    state.receive(Signal("shareStarted", epoch: 1, revision: 2))
    state.receive(Signal("shareStopped", epoch: 1, revision: 3))
    let received4 = state.receive(Signal("shareStarted", epoch: 1, revision: 4))
    #expect(!received4)
    let received5 = state.receive(Signal("shareStarted", epoch: 2, revision: 5))
    #expect(received5)
    let received6 = state.receive(Signal("shareStopped", epoch: 1, revision: 6))
    #expect(!received6)
    #expect(state.sharing)
}

@Test func screenCannotStartBeforeConversation() {
    var state = SessionGuard()
    let received7 = state.receive(Signal("shareStarted", epoch: 1, revision: 1))
    #expect(!received7)
    #expect(!state.sharing)
    let received8 = state.receive(Signal("started", revision: 1))
    #expect(!received8)
}

@Test func configurationRejectsWrongRoleAndInsecureEndpoint() throws {
    let token = String(repeating: "a", count: 64)
    #expect(throws: StandError.self) {
        try StandConnection(server: URL(string: "ws://localhost:8787")!, token: token,
                            role: .recipient, iceServers: [], relayOnly: false)
    }
    let data = Data("""
    {"server":"wss://example.org","token":"\(token)","role":"helper","iceServers":[],"relayOnly":false}
    """.utf8)
    #expect(throws: StandError.self) { try StandConnection.decode(data, expectedRole: .recipient) }
}

@Test func relayOnlyRequiresTURNAndCredentialsNeverBelongInURL() {
    #expect(throws: StandError.self) {
        try StandConnection(server: URL(string: "wss://example.org")!, token: String(repeating: "b", count: 64),
                            role: .helper, iceServers: [], relayOnly: true)
    }
    #expect(throws: StandError.self) {
        try StandConnection(server: URL(string: "wss://example.org?token=secret")!, token: String(repeating: "b", count: 64),
                            role: .helper, iceServers: [], relayOnly: false)
    }
}

@Test func familyEnrollmentRejectsInsecureURLsAndWrongRole() throws {
    let data = Data("""
    {"api":"http://example.org","enrollmentToken":"\(String(repeating:"a",count:64))","role":"recipient"}
    """.utf8)
    let config = try JSONDecoder().decode(FamilyConfiguration.self,from:data)
    #expect(throws:StandError.self) { try config.validated(for:.recipient) }
    let secure = Data("""
    {"api":"https://example.org","token":"\(String(repeating:"b",count:64))","role":"helper"}
    """.utf8)
    let helper = try JSONDecoder().decode(FamilyConfiguration.self,from:secure)
    #expect(throws:StandError.self) { try helper.validated(for:.recipient) }
}

@Test func familySnapshotDecodesBackendWireFormat() throws {
    let data=Data("""
    {"device":{"id":"d","name":"Олена","role":"recipient"},"revision":9,"families":[{"id":"f","creator_id":"h","owner_id":"d","recipient":{"id":"d","name":"Олена"},"helpers":[{"id":"h","name":"Юрій","confirmed":true}],"requests":[{"id":"r","family_id":"f","state":"pending","expires_at":"2026-10-26T00:00:00.000Z"}],"sessions":[],"pendingConfirmation":false}]}
    """.utf8)
    let decoder=JSONDecoder();decoder.keyDecodingStrategy = .convertFromSnakeCase
    let snapshot=try decoder.decode(FamilySnapshot.self,from:data)
    #expect(snapshot.families.first?.ownerId == "d")
    #expect(snapshot.families.first?.requests.first?.familyId == "f")
    #expect(snapshot.revision == 9)
}
