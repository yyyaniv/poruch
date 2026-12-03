#if canImport(ScreenCaptureKit)
import Foundation
import ScreenCaptureKit
import AVFAudio
import CoreMedia

@MainActor
final class ScreenCaptureService: NSObject, SCContentSharingPickerObserver, SCStreamDelegate, SCStreamOutput {
    var onStarted: (() -> Void)?
    var onStopped: (() -> Void)?
    var onFailure: (() -> Void)?
    var onSample: ((CMSampleBuffer) -> Void)?
    private var stream: SCStream?
    private var allowed = false
    private var generation = UUID()
    private let sampleQueue = DispatchQueue(label: "ua.poruch.capture")
    private let gate = NSLock()
    private nonisolated(unsafe) var accepting = false
    private nonisolated(unsafe) var sampleSink: ((CMSampleBuffer) -> Void)?

    override init() {
        super.init()
        SCContentSharingPicker.shared.add(self)
    }

    func present() {
        guard stream == nil, !allowed else { return }
        guard SCContentSharingPicker.shared.isAvailable else { onFailure?(); return }
        allowed = true
        generation = UUID()
        var config = SCContentSharingPickerConfiguration()
        config.showsMicrophoneControl = false
        config.showsCameraControl = false
        SCContentSharingPicker.shared.defaultConfiguration = config
        SCContentSharingPicker.shared.isActive = true
        SCContentSharingPicker.shared.present()
    }

    func stop() {
        allowed = false
        generation = UUID()
        gate.lock()
        accepting = false
        sampleSink = nil
        gate.unlock()
        SCContentSharingPicker.shared.isActive = false
        let old = stream
        stream = nil
        if let old { Task { try? await old.stopCapture() } }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in self.stop(); self.onStopped?() }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor in self.stop(); self.onFailure?() }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        Task { @MainActor in
            guard self.allowed, self.stream == nil else { return }
            let current = self.generation
            do {
                let audio = AVAudioSession.sharedInstance()
                try audio.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
                try audio.setActive(true)
                let config = SCStreamConfiguration()
                config.width = 720
                config.height = 1280
                config.capturesAudio = false
                let capture = SCStream(filter: filter, configuration: config, delegate: self)
                try capture.addStreamOutput(self, type: .screen, sampleHandlerQueue: self.sampleQueue)
                self.stream = capture
                try await capture.startCapture()
                guard self.allowed, self.generation == current, self.stream === capture else {
                    try? await capture.stopCapture()
                    return
                }
                self.openSampleGate()
                self.onStarted?()
            } catch {
                guard self.generation == current else { return }
                self.stop()
                self.onFailure?()
            }
        }
    }

    private func openSampleGate() {
        gate.lock()
        sampleSink = onSample
        accepting = true
        gate.unlock()
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in
            guard self.stream === stream else { return }
            self.stop()
            self.onStopped?()
        }
    }

    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen else { return }
        gate.lock()
        defer { gate.unlock() }
        if accepting { sampleSink?(sampleBuffer) }
    }
}
#else
import Foundation
import CoreMedia

/// iOS Simulator не має ScreenCaptureKit: показ екрана там недоступний, розмова працює.
@MainActor
final class ScreenCaptureService: NSObject {
    var onStarted: (() -> Void)?
    var onStopped: (() -> Void)?
    var onFailure: (() -> Void)?
    var onSample: ((CMSampleBuffer) -> Void)?
    func present() { onFailure?() }
    func stop() {}
}
#endif
