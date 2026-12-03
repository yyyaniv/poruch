import Foundation
import CoreMedia
import CoreVideo
import WebRTC
import PoruchCore
#if os(macOS)
import ImageIO
import UniformTypeIdentifiers
#endif
#if os(iOS)
import ImageIO
#if canImport(ScreenCaptureKit)
import ScreenCaptureKit
#endif
#endif

final class MediaSession: NSObject, RTCPeerConnectionDelegate, RTCVideoRenderer, RTCDataChannelDelegate {
    var onSignal: ((Signal) -> Void)?
    var onState: ((RTCPeerConnectionState) -> Void)?
    var onRemoteVideo: ((RTCVideoTrack) -> Void)?
    var onFrame: (() -> Void)?
    var onAnnotation: ((Data) -> Void)?
    var onAnnotationFailure: (() -> Void)?
    var onError: (() -> Void)?
    private let factory: RTCPeerConnectionFactory
    private var peer: RTCPeerConnection?
    private var audioTrack: RTCAudioTrack?
    private var videoTrack: RTCVideoTrack?
    private var remoteVideoTrack: RTCVideoTrack?
    private var videoSource: RTCVideoSource?
    private var capturer: RTCVideoCapturer?
    private var pendingCandidates: [RTCIceCandidate] = []
    private let frameLock = NSLock()
    private var acceptingFrames = false
    private var frameGeneration = 0
    private var healthChannel: RTCDataChannel?
    private var annotationChunks: [Data] = []
    private var annotationTimer: Timer?
    private var annotationDeadline = 0.0
    private var incomingAnnotation = AnnotationAssembler()
    #if os(macOS)
    private var latestFrame: RTCVideoFrame?
    private var remoteVideoAllowed = false
    #endif
    private var healthTimer: Timer?
    private var lastHealth = ProcessInfo.processInfo.systemUptime
    private let recipient: Bool

    init(connection: StandConnection) {
        recipient = connection.role == .recipient
        RTCInitializeSSL()
        factory = RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(), decoderFactory: RTCDefaultVideoDecoderFactory())
        super.init()
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        config.iceServers = connection.iceServers.map { RTCIceServer(urlStrings: $0.urls, username: $0.username, credential: $0.credential) }
        config.iceTransportPolicy = connection.relayOnly ? .relay : .all
        peer = factory.peerConnection(with: config, constraints: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil), delegate: self)
        let source = factory.audioSource(with: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil))
        let audio = factory.audioTrack(with: source, trackId: "voice")
        audio.isEnabled = false
        audioTrack = audio
        peer?.add(audio, streamIds: ["poruch"])
        if recipient {
            let source = factory.videoSource(forScreenCast: true)
            videoSource = source
            capturer = RTCVideoCapturer(delegate: source)
            let video = factory.videoTrack(with: source, trackId: "screen")
            video.isEnabled = false
            videoTrack = video
            peer?.add(video, streamIds: ["poruch"])
            let health = RTCDataChannelConfiguration()
            health.isOrdered = true
            healthChannel = peer?.dataChannel(forLabel: "health", configuration: health)
            healthChannel?.delegate = self
        }
    }

    func setMuted(_ value: Bool) { audioTrack?.isEnabled = !value }

    func start() {
        audioTrack?.isEnabled = true
        if recipient { createDescription(offer: true) }
    }

    func handle(_ signal: Signal) {
        guard let peer else { return }
        switch signal.type {
        case "offer", "answer":
            guard let sdp = signal.sdp else { return }
            peer.setRemoteDescription(RTCSessionDescription(type: signal.type == "offer" ? .offer : .answer, sdp: sdp)) { [weak self, weak peer] error in
                DispatchQueue.main.async {
                    guard let self, let peer, self.peer === peer else { return }
                    guard error == nil else { self.onError?(); return }
                    for candidate in self.pendingCandidates { peer.add(candidate) { _ in } }
                    self.pendingCandidates.removeAll()
                    if signal.type == "offer" { self.createDescription(offer: false) }
                }
            }
        case "candidate":
            guard let sdp = signal.candidate, let index = signal.sdpMLineIndex else { return }
            let candidate = RTCIceCandidate(sdp: sdp, sdpMLineIndex: index, sdpMid: signal.sdpMid)
            if peer.remoteDescription == nil { pendingCandidates.append(candidate) }
            else { peer.add(candidate) { _ in } }
        default: break
        }
    }

    private func createDescription(offer: Bool) {
        guard let peer else { return }
        let completion: (RTCSessionDescription?, Error?) -> Void = { [weak self, weak peer] description, error in
            guard let description, error == nil, let peer else {
                DispatchQueue.main.async { self?.onError?() }
                return
            }
            peer.setLocalDescription(description) { error in
                DispatchQueue.main.async {
                    guard let self, self.peer === peer else { return }
                    guard error == nil else { self.onError?(); return }
                    self.onSignal?(Signal(offer ? "offer" : "answer", sdp: description.sdp))
                }
            }
        }
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        if offer { peer.offer(for: constraints, completionHandler: completion) }
        else { peer.answer(for: constraints, completionHandler: completion) }
    }

    func enableScreen(epoch: Int) {
        frameLock.lock()
        frameGeneration = epoch
        acceptingFrames = true
        videoTrack?.isEnabled = true
        frameLock.unlock()
    }

    func disableScreen() {
        frameLock.lock()
        acceptingFrames = false
        videoTrack?.isEnabled = false
        frameLock.unlock()
        #if os(macOS)
        latestFrame = nil
        remoteVideoAllowed = false
        #endif
    }

    func sendAnnotation(_ data: Data) -> Bool {
        guard !recipient, (1...130_000).contains(data.count), annotationChunks.isEmpty,
              let channel = healthChannel, channel.readyState == .open else { return false }
        let parts = stride(from: 0, to: data.count, by: 8_000).map { offset in
            data.subdata(in: offset..<min(offset + 8_000, data.count))
        }
        guard parts.count <= 20 else { return false }
        annotationChunks = parts.enumerated().map { index, bytes in
            var envelope = Data([0x41, UInt8(index), UInt8(parts.count)])
            envelope.append(bytes)
            return envelope
        }
        annotationDeadline = ProcessInfo.processInfo.systemUptime + 10
        annotationTimer?.invalidate()
        annotationTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] timer in
            guard let self, let channel = self.healthChannel, channel.readyState == .open else {
                self?.annotationChunks.removeAll(); self?.onAnnotationFailure?(); timer.invalidate(); return
            }
            if ProcessInfo.processInfo.systemUptime > self.annotationDeadline {
                self.annotationChunks.removeAll(); self.onAnnotationFailure?(); timer.invalidate(); self.annotationTimer = nil; return
            }
            guard channel.bufferedAmount < 32_000 else { return }
            guard !self.annotationChunks.isEmpty else { timer.invalidate(); self.annotationTimer = nil; return }
            if !channel.sendData(RTCDataBuffer(data: self.annotationChunks.removeFirst(), isBinary: true)) {
                self.annotationChunks.removeAll(); timer.invalidate(); self.onAnnotationFailure?()
            }
        }
        return true
    }

    #if os(macOS)
    func freezeFrame() -> Data? {
        guard remoteVideoAllowed, let frame = latestFrame else { return nil }
        return FrozenFrame.jpeg(frame)
    }
    func setRemoteVideoAllowed(_ allowed: Bool) {
        remoteVideoAllowed = allowed
        if !allowed { latestFrame = nil }
    }
    #endif

    func clearFrozenFrame() {
        #if os(macOS)
        latestFrame = nil
        remoteVideoAllowed = false
        #endif
        incomingAnnotation.reset()
        annotationChunks.removeAll()
        annotationTimer?.invalidate()
        annotationTimer = nil
    }

    func push(_ sample: CMSampleBuffer, epoch: Int) {
        frameLock.lock()
        defer { frameLock.unlock() }
        guard acceptingFrames, frameGeneration == epoch, let capturer, let source = videoSource,
              sample.isValid, let image = CMSampleBufferGetImageBuffer(sample) else { return }
        let seconds = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample))
        guard seconds.isFinite, seconds >= 0, seconds < Double(Int64.max) / 1_000_000_000 else { return }
        let timestamp = Int64(seconds * 1_000_000_000)
        var rotation = RTCVideoRotation._0
        #if os(iOS) && canImport(ScreenCaptureKit)
        if let metadata = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let raw = metadata.first?[.videoOrientation] as? NSNumber,
           let orientation = CGImagePropertyOrientation(rawValue: raw.uint32Value) {
            switch orientation {
            case .right, .rightMirrored: rotation = ._90
            case .down, .downMirrored: rotation = ._180
            case .left, .leftMirrored: rotation = ._270
            default: break
            }
        }
        #endif
        source.capturer(capturer, didCapture: RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: image), rotation: rotation, timeStampNs: timestamp))
    }

    func close() {
        disableScreen()
        audioTrack?.isEnabled = false
        healthTimer?.invalidate()
        annotationTimer?.invalidate()
        annotationTimer = nil
        annotationChunks.removeAll()
        incomingAnnotation.reset()
        #if os(macOS)
        latestFrame = nil
        remoteVideoAllowed = false
        #endif
        healthTimer = nil
        healthChannel?.delegate = nil
        healthChannel?.close()
        healthChannel = nil
        remoteVideoTrack?.remove(self)
        remoteVideoTrack = nil
        peer?.delegate = nil
        peer?.close()
        peer = nil
        pendingCandidates.removeAll()
        audioTrack = nil
        videoTrack = nil
        capturer = nil
        videoSource = nil
    }

    private func receiveVideo(_ track: RTCVideoTrack) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.peer != nil else { return }
            self.remoteVideoTrack?.remove(self)
            self.remoteVideoTrack = track
            track.add(self)
            self.onRemoteVideo?(track)
        }
    }

    func setSize(_ size: CGSize) {}
    func renderFrame(_ frame: RTCVideoFrame?) {
        guard let frame else { return }
        DispatchQueue.main.async { [weak self] in
            guard self?.peer != nil else { return }
            #if os(macOS)
            guard self?.remoteVideoAllowed == true else { return }
            self?.latestFrame = frame
            #endif
            self?.onFrame?()
        }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.peer === peerConnection else { return }
            if newState == .connected { self.startHealthWatchdog() }
            self.onState?(newState)
        }
    }
    private func startHealthWatchdog() {
        guard healthTimer == nil else { return }
        lastHealth = ProcessInfo.processInfo.systemUptime
        healthTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, self.peer != nil else { return }
            if ProcessInfo.processInfo.systemUptime - self.lastHealth > 5 {
                self.healthTimer?.invalidate()
                self.healthTimer = nil
                self.onError?()
                return
            }
            if let channel = self.healthChannel, channel.readyState == .open, channel.bufferedAmount < 1024 {
                channel.sendData(RTCDataBuffer(data: Data("ping".utf8), isBinary: false))
            }
        }
    }
    func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) { }
    func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.peer != nil, dataChannel === self.healthChannel else { return }
            if buffer.isBinary {
                guard self.recipient else { return }
                if let packet = self.incomingAnnotation.append(buffer.data) { self.onAnnotation?(packet) }
                return
            }
            guard buffer.data.count < 16 else { return }
            if buffer.data == Data("ping".utf8) {
                dataChannel.sendData(RTCDataBuffer(data: Data("pong".utf8), isBinary: false))
            } else if buffer.data == Data("pong".utf8) {
                self.lastHealth = ProcessInfo.processInfo.systemUptime
            }
        }
    }
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd rtpReceiver: RTCRtpReceiver, streams: [RTCMediaStream]) {
        if let video = rtpReceiver.track as? RTCVideoTrack { receiveVideo(video) }
    }
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {
        if let video = stream.videoTracks.first { receiveVideo(video) }
    }
    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.peer === peerConnection else { return }
            self.onSignal?(Signal("candidate", candidate: candidate.sdp, sdpMid: candidate.sdpMid, sdpMLineIndex: candidate.sdpMLineIndex))
        }
    }
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.peer === peerConnection, dataChannel.label == "health", self.healthChannel == nil else {
                dataChannel.close()
                return
            }
            self.healthChannel = dataChannel
            dataChannel.delegate = self
        }
    }
}
