import Foundation

public enum VideoMode: String, Codable, Sendable { case none, screen, camera }

/// A local consent epoch. Permission and capture callbacks must match it before enabling a track.
public struct VideoConsent: Sendable {
    public private(set) var mode: VideoMode = .none
    public private(set) var epoch = 0
    public private(set) var conversation = false
    public private(set) var ended = false
    private var pending: VideoMode = .none
    public init() {}
    public mutating func beginConversation() { if !ended { conversation = true } }
    public mutating func request(_ next: VideoMode) -> Int? {
        guard conversation, !ended, mode == .none, pending == .none, next != .none else { return nil }
        epoch += 1
        pending = next
        return epoch
    }
    @discardableResult public mutating func activate(_ next: VideoMode, epoch value: Int) -> Bool {
        guard !ended, conversation, pending == next, epoch == value else { return false }
        pending = .none
        mode = next
        return true
    }
    public mutating func stop() { epoch += 1; mode = .none; pending = .none }
    public mutating func end() { stop(); conversation = false; ended = true }
}

public struct AnnotationPoint: Codable, Sendable {
    public let x: Double, y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
    public var isValid: Bool { x.isFinite && y.isFinite && (0...1).contains(x) && (0...1).contains(y) }
}
public struct AnnotationMark: Codable, Sendable {
    public let points: [AnnotationPoint]
    public init(points: [AnnotationPoint]) { self.points = points }
    public var isValid: Bool { (1...256).contains(points.count) && points.allSatisfy(\.isValid) }
}
public struct AnnotationPacket: Codable, Sendable {
    public let epoch: Int
    public let image: Data
    public let marks: [AnnotationMark]
    public init(epoch: Int, image: Data, marks: [AnnotationMark]) { self.epoch = epoch; self.image = image; self.marks = marks }
    public func isValid(role: StandRole, activeEpoch: Int, videoActive: Bool) -> Bool {
        role == .helper && videoActive && epoch == activeEpoch && epoch > 0 &&
        (1...90_000).contains(image.count) && (1...24).contains(marks.count) && marks.allSatisfy(\.isValid)
    }
}

/// Ordered reliable WebRTC data channel chunks; never holds more than 130 KB.
public struct AnnotationAssembler: Sendable {
    private var bytes = Data()
    private var count = 0
    private var next = 0
    public init() {}
    public mutating func reset() { bytes.removeAll(); count = 0; next = 0 }
    public mutating func append(_ chunk: Data) -> Data? {
        guard (4...8_003).contains(chunk.count), chunk[0] == 0x41 else { reset(); return nil }
        let index = Int(chunk[1]), total = Int(chunk[2])
        if index == 0 { reset() }
        guard (1...20).contains(total), index == next, (count == 0 || count == total),
              bytes.count + chunk.count - 3 <= 130_000 else { reset(); return nil }
        count = total
        bytes.append(chunk.dropFirst(3))
        next += 1
        guard next == total else { return nil }
        let result = bytes
        reset()
        return result
    }
}

public enum TrainingStep: Int, CaseIterable, Sendable { case request, helper, consent, video, stop }
public struct TrainingFlow: Sendable {
    public private(set) var step: TrainingStep = .request
    public init() {}
    public mutating func advance() { step = TrainingStep(rawValue: min(step.rawValue + 1, TrainingStep.stop.rawValue))! }
    public mutating func reset() { step = .request }
}
public enum ReadinessPolicy {
    public static func voiceReady(apiOnline: Bool, familyConfigured: Bool, microphoneAllowed: Bool, cameraAllowed: Bool) -> Bool {
        apiOnline && familyConfigured && microphoneAllowed
    }
}
public enum VideoBackgroundPolicy {
    public static func stopCapture(mode: VideoMode, cameraStarting: Bool) -> Bool {
        mode == .camera || cameraStarting
    }
}
