import Foundation
import Testing
@testable import PoruchCore

private func enrollment(api: String = "https://192.168.0.10:8788", role: String = "recipient",
                        extra: String = #","trustedCertificate":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA""#) -> Data {
    Data(#"{"api":"\#(api)","enrollmentToken":"\#(String(repeating: "a", count: 64))","role":"\#(role)"\#(extra)}"#.utf8)
}

private func link(_ data: Data, key: String = "d") -> URL {
    URL(string: "poruch://enroll?\(key)=\(data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: ""))")!
}

@Test func recipientEnrollmentLinkRoundTripsAndRequiresPin() throws {
    let configuration = try RecipientEnrollment.decode(link(enrollment()))
    #expect(configuration.api.host == "192.168.0.10")
    let again = try RecipientEnrollment.decode(try RecipientEnrollment.link(for: configuration))
    #expect(again.enrollmentToken == configuration.enrollmentToken)
    #expect(try RecipientEnrollment.link(for: configuration).absoluteString.hasPrefix("poruch://enroll?d="))
}

@Test func recipientEnrollmentRejectsUnsafeLinks() {
    #expect(throws: StandError.self) { try RecipientEnrollment.decode(link(enrollment(extra: ""))) }
    #expect(throws: StandError.self) { try RecipientEnrollment.decode(link(enrollment(api: "http://192.168.0.10:8788"))) }
    #expect(throws: StandError.self) { try RecipientEnrollment.decode(link(enrollment(role: "helper"))) }
    #expect(throws: StandError.self) { try RecipientEnrollment.decode(link(enrollment(), key: "x")) }
    #expect(throws: StandError.self) { try RecipientEnrollment.decode(URL(string: "poruch://enroll?d=@@@")!) }
    #expect(throws: StandError.self) { try RecipientEnrollment.decode(URL(string: "https://enroll?d=AAAA")!) }
}

private func snapshot(request: String = "pending", declined: [String] = [], confirmed: Bool = true,
                      role: String = "helper", pendingConfirmation: Bool = false,
                      expires: String = "2026-12-01T10:05:00.000Z",
                      sessions: String = "[]") throws -> FamilySnapshot {
    let json = """
    {"device":{"id":"h","name":"Юрій","role":"\(role)"},"revision":3,"families":[{"id":"f","creator_id":"h","owner_id":"r",
    "recipient":{"id":"r","name":"Олена"},"helpers":[{"id":"h","name":"Юрій","confirmed":\(confirmed)},{"id":"m","name":"Марія","confirmed":true}],
    "requests":[{"id":"q","family_id":"f","state":"\(request)","expires_at":"\(expires)","declined_by":[\(declined.map { "\"\($0)\"" }.joined(separator: ","))]}],
    "sessions":\(sessions),"pendingConfirmation":\(pendingConfirmation)}]}
    """
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return try decoder.decode(FamilySnapshot.self, from: Data(json.utf8))
}

private let now = ISO8601DateFormatter().date(from: "2026-12-01T10:00:00Z")!

private func sessions(helperId: String = "m", requestId: String = "q", createdAt: String? = nil) -> String {
    let timestamp = createdAt.map { ",\"created_at\":\"\($0)\"" } ?? ""
    return """
    [{"id":"s","request_id":"\(requestId)","recipient_id":"r","helper_id":"\(helperId)","state":"awaitingRecipient"\(timestamp)}]
    """
}

@Test func incomingCallAppearsForPendingRequestAndNamesRecipient() throws {
    let call = IncomingCall.current(in: try snapshot(), now: now, offline: false)
    #expect(call?.id == "q")
    #expect(call?.name == "Олена")
}

@Test func incomingCallDisappearsWhenNoLongerAnswerable() throws {
    #expect(IncomingCall.current(in: try snapshot(request: "accepted"), now: now, offline: false) == nil)
    #expect(IncomingCall.current(in: try snapshot(request: "cancelled"), now: now, offline: false) == nil)
    #expect(IncomingCall.current(in: try snapshot(request: "expired"), now: now, offline: false) == nil)
    #expect(IncomingCall.current(in: try snapshot(request: "declined"), now: now, offline: false) == nil)
    #expect(IncomingCall.current(in: try snapshot(declined: ["h"]), now: now, offline: false) == nil)
    #expect(IncomingCall.current(in: try snapshot(), now: ISO8601DateFormatter().date(from: "2026-12-01T10:06:00Z")!, offline: false) == nil)
    #expect(IncomingCall.current(in: try snapshot(), now: now, offline: true) == nil)
}

@Test func incomingCallIgnoresRecipientUnconfirmedAndPendingMembership() throws {
    #expect(IncomingCall.current(in: try snapshot(role: "recipient"), now: now, offline: false) == nil)
    #expect(IncomingCall.current(in: try snapshot(confirmed: false), now: now, offline: false) == nil)
    #expect(IncomingCall.current(in: try snapshot(pendingConfirmation: true), now: now, offline: false) == nil)
    #expect(IncomingCall.current(in: nil, now: now, offline: false) == nil)
}

@Test func anotherHelperTakesOverTheRingingCall() throws {
    let previous = try #require(IncomingCall.current(in: try snapshot(), now: now, offline: false))
    let accepted = try snapshot(request: "accepted", sessions: sessions())
    #expect(IncomingCall.takenOver(previous: previous, in: accepted) ==
            IncomingCall.TakenOver(recipientName: "Олена", helperName: "Марія"))
}

@Test func ownAcceptanceAndUnrelatedSessionsAreNotTakeovers() throws {
    let previous = try #require(IncomingCall.current(in: try snapshot(), now: now, offline: false))
    let own = try snapshot(request: "accepted", sessions: sessions(helperId: "h"))
    let unrelated = try snapshot(request: "accepted", sessions: sessions(requestId: "other"))
    let declined = try snapshot(request: "accepted", declined: ["h"], sessions: sessions())
    #expect(IncomingCall.takenOver(previous: previous, in: own) == nil)
    #expect(IncomingCall.takenOver(previous: previous, in: unrelated) == nil)
    #expect(IncomingCall.takenOver(previous: previous, in: declined) == nil)
}

@Test(arguments: ["pending", "declined", "expired", "cancelled"])
func onlyAcceptedCallsCanBeTakenOver(state: String) throws {
    let previous = try #require(IncomingCall.current(in: try snapshot(), now: now, offline: false))
    let updated = try snapshot(request: state, sessions: sessions())
    #expect(IncomingCall.takenOver(previous: previous, in: updated) == nil)
}

@Test func sessionTimestampIsOptionalInSnapshots() throws {
    let timestamp = "2026-12-01T10:00:15.000Z"
    let withDate = try snapshot(sessions: sessions(createdAt: timestamp))
    let withoutDate = try snapshot(sessions: sessions())
    #expect(withDate.families.first?.sessions.first?.createdAt == timestamp)
    #expect(withoutDate.families.first?.sessions.first?.createdAt == nil)
}

@Test func ringtoneIsLimitedInTime() {
    let start = Date(timeIntervalSince1970: 1000)
    #expect(IncomingCall.isRinging(since: start, now: start.addingTimeInterval(1)))
    #expect(IncomingCall.isRinging(since: start, now: start.addingTimeInterval(IncomingCall.ringLimit - 1)))
    #expect(!IncomingCall.isRinging(since: start, now: start.addingTimeInterval(IncomingCall.ringLimit)))
    #expect(!IncomingCall.isRinging(since: start, now: start.addingTimeInterval(-5)))
}
