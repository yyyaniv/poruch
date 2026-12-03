import Testing
@testable import PoruchCore

@Test func timelineUsesLocalElapsedTimeAndEndsPermanently() {
    var timeline = SessionTimeline()
    timeline.record(.connecting, uptime: 100)
    timeline.record(.voiceConnected, uptime: 102.5)
    timeline.record(.screenStarted, uptime: 104)
    timeline.record(.screenStopped, uptime: 105)
    timeline.record(.mediaStopped, uptime: 106)
    timeline.record(.firstFrame, uptime: 107)
    #expect(timeline.entries.map(\.elapsed) == [0, 2.5, 4, 5, 6])
    #expect(timeline.entries.last?.event == .mediaStopped)
}

@Test func timelineRejectsInvalidOrOutOfOrderClockAndKeepsTerminalEvent() {
    var timeline = SessionTimeline()
    timeline.record(.connecting, uptime: .nan)
    timeline.record(.connecting, uptime: 20)
    timeline.record(.joined, uptime: 19)
    #expect(timeline.entries.count == 1)
    for value in 21..<200 { timeline.record(.screenStarted, uptime: Double(value)) }
    timeline.record(.mediaStopped, uptime: 201)
    #expect(timeline.entries.count == 64)
    #expect(timeline.entries.last?.event == .mediaStopped)
    #expect(SessionTimeline().entries.isEmpty)
}
