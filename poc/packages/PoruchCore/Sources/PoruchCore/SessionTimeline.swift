import Foundation

/// Bounded, in-memory observations. No identity, tokens, media, or wall-clock timestamps.
public struct SessionTimeline: Sendable {
    public enum Event: String, Sendable {
        case requestSending, requestCreated, requestObserved, requestAccepted
        case connecting, joined, conversationStarted, voiceConnected, screenStarted, firstFrame
        case screenStopped, cameraStarted, cameraStopped, mediaStopped
    }
    public struct Entry: Sendable {
        public let event: Event
        public let elapsed: TimeInterval
    }
    public private(set) var entries: [Entry] = []
    private var origin: TimeInterval?
    public init() {}

    public mutating func record(_ event: Event, uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard uptime.isFinite, uptime >= 0 else { return }
        if origin == nil { origin = uptime }
        let elapsed = uptime - origin!
        guard elapsed >= (entries.last?.elapsed ?? 0), entries.last?.event != .mediaStopped else { return }
        // Keep the terminal observation even after a long session with repeated sharing.
        if entries.count >= 63 && event != .mediaStopped { return }
        entries.append(Entry(event: event, elapsed: elapsed))
    }
}
