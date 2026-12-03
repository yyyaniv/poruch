import Foundation
import Testing
@testable import PoruchCore

@Test func videoConsentRejectsStaleCameraCompletionAndCleansUp() {
    var flow = VideoConsent()
    flow.beginConversation()
    let first = flow.request(.camera)
    #expect(first != nil)
    flow.stop()
    let stale = flow.activate(.camera, epoch: first!)
    #expect(!stale)
    let second = flow.request(.camera)!
    let active = flow.activate(.camera, epoch: second)
    #expect(active)
    let overlapping = flow.request(.screen)
    #expect(overlapping == nil)
    flow.stop()
    #expect(flow.mode == .none)
    flow.end()
    #expect(flow.request(.camera) == nil)
}

@Test func annotationsRejectMalformedBoundsRoleAndEpoch() {
    let mark = AnnotationMark(points: [.init(x: 0.1, y: 0.2), .init(x: 0.8, y: 0.9)])
    let image = Data(repeating: 0x42, count: 100)
    let valid = AnnotationPacket(epoch: 2, image: image, marks: [mark])
    #expect(valid.isValid(role: .helper, activeEpoch: 2, videoActive: true))
    #expect(!valid.isValid(role: .recipient, activeEpoch: 2, videoActive: true))
    #expect(!valid.isValid(role: .helper, activeEpoch: 3, videoActive: true))
    #expect(!valid.isValid(role: .helper, activeEpoch: 2, videoActive: false))
    #expect(!AnnotationPacket(epoch: 2, image: Data(repeating: 0, count: 90_001), marks: [mark]).isValid(role: .helper, activeEpoch: 2, videoActive: true))
    #expect(!AnnotationPacket(epoch: 2, image: image, marks: [.init(points: [.init(x: .nan, y: 0)])]).isValid(role: .helper, activeEpoch: 2, videoActive: true))
}

@Test func demoResetsWithoutRealSessionAndReadinessDoesNotRequireCamera() {
    var demo = TrainingFlow()
    demo.advance(); demo.advance()
    #expect(demo.step == .consent)
    demo.reset()
    #expect(demo.step == .request)
    #expect(ReadinessPolicy.voiceReady(apiOnline: true, familyConfigured: true, microphoneAllowed: true, cameraAllowed: false))
    #expect(!ReadinessPolicy.voiceReady(apiOnline: false, familyConfigured: true, microphoneAllowed: true, cameraAllowed: true))
}

@Test func annotationChunksAreBoundedOrderedAndResetOnStop() {
    var assembly = AnnotationAssembler()
    let first = Data([0x41, 0, 2, 1, 2])
    let second = Data([0x41, 1, 2, 3, 4])
    #expect(assembly.append(first) == nil)
    #expect(assembly.append(first) == nil) // a new first chunk supersedes an incomplete packet
    #expect(assembly.append(second) == Data([1, 2, 3, 4]))
    assembly.reset()
    #expect(assembly.append(second) == nil)
    #expect(assembly.append(first) == nil)
    #expect(assembly.append(second) == Data([1, 2, 3, 4]))
    #expect(assembly.append(Data(repeating: 0, count: 8_004)) == nil)
}

@Test func cameraSignalsCannotResumeAfterStopOrEnd() {
    var state = SessionGuard()
    let started = state.receive(Signal("started", revision: 1))
    let cameraStarted = state.receive(Signal("cameraStarted", epoch: 1, revision: 2))
    #expect(started && cameraStarted)
    #expect(state.videoMode == .camera)
    let cameraStopped = state.receive(Signal("cameraStopped", epoch: 1, revision: 3))
    #expect(cameraStopped)
    #expect(state.videoMode == .none)
    let stale = state.receive(Signal("cameraStarted", epoch: 1, revision: 4))
    let ended = state.receive(Signal("ended", revision: 5))
    let afterEnd = state.receive(Signal("cameraStarted", epoch: 2, revision: 6))
    #expect(!stale && ended && !afterEnd)
}

@Test func backgroundStopsCameraButKeepsConsentedScreenFlow() {
    #expect(VideoBackgroundPolicy.stopCapture(mode: .camera, cameraStarting: false))
    #expect(VideoBackgroundPolicy.stopCapture(mode: .none, cameraStarting: true))
    #expect(!VideoBackgroundPolicy.stopCapture(mode: .screen, cameraStarting: false))
}
