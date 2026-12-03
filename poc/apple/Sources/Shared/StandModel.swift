import Foundation
import Combine
import AVFoundation
import WebRTC
import PoruchCore
import ImageIO
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif

@MainActor
final class StandModel: ObservableObject {
    @Published private(set) var timeline = SessionTimeline()
    @Published private(set) var configured = false
    @Published private(set) var joined = false
    @Published private(set) var waiting = false
    @Published private(set) var helperReady = false
    @Published private(set) var conversationStarted = false
    @Published private(set) var conversationBeganAt: Date?
    @Published private(set) var mediaConnected = false
    @Published private(set) var sharing = false
    @Published private(set) var remoteScreenVisible = false
    @Published private(set) var shareRequested = false
    @Published private(set) var cameraRequested = false
    @Published private(set) var cameraStarting = false
    @Published private(set) var videoMode: VideoMode = .none
    @Published private(set) var selectingScreen = false
    @Published private(set) var muted = false
    @Published private(set) var ended = false
    @Published private(set) var error: String?
    @Published private(set) var remoteVideo: RTCVideoTrack?
    @Published private(set) var firstFrameReceived = false
    @Published private(set) var screenStale = false
    @Published private(set) var frozenAnnotation: AnnotationPacket?
    @Published private(set) var receivedAnnotation: AnnotationPacket?
    @Published private(set) var serverName = ""
    @Published private(set) var relayOnly = false
    let role: StandRole
    private let signaling = SignalingClient()
    private var connection: StandConnection?
    private var media: MediaSession?
    private var guardState = SessionGuard()
    private var frameTimer: Timer?
    private var lastFrame = ProcessInfo.processInfo.systemUptime
    private var mediaFailureTimer: Timer?
    private var nextEpoch = 0
    private var videoConsent = VideoConsent()
    private var localCaptureActive = false
    private var operation = UUID()
    private var automaticVoice = false
    private var preparingVoice = false
    private var observers: [NSObjectProtocol] = []
    #if DEBUG && os(macOS)
    private var silentActivity: NSObjectProtocol?
    #endif
    #if os(iOS)
    private let capture = ScreenCaptureService()
    let camera = CameraCaptureService()
    static let recipientCameraEnabled = false
    #endif

    init(role: StandRole) {
        self.role = role
        connection = IdentityStore.load(role: role)
        configured = connection != nil
        serverName = connection?.server.host ?? ""
        relayOnly = connection?.relayOnly ?? false
        signaling.onSignal = { [weak self] in self?.receive($0) }
        signaling.onFailure = { [weak self] in
            guard let self, !self.guardState.ended else { return }
            self.fail("Зв’язок перервався.")
        }
        #if os(iOS)
        capture.onStarted = { [weak self] in
            guard let self, self.mediaConnected, !self.guardState.ended,
                  self.videoConsent.activate(.screen, epoch: self.nextEpoch) else { self?.capture.stop(); return }
            self.selectingScreen = false
            self.localCaptureActive = true
            self.videoMode = .screen
            self.sharing = true
            self.media?.enableScreen(epoch: self.nextEpoch)
            self.signaling.send(Signal("shareStarted", epoch: self.nextEpoch))
        }
        capture.onStopped = { [weak self] in self?.stopScreen() }
        capture.onFailure = { [weak self] in
            self?.stopScreen()
            self?.error = "Не вдалося почати показ екрана. Розмова може тривати."
        }
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.end() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, VideoBackgroundPolicy.stopCapture(mode: self.videoMode, cameraStarting: self.cameraStarting) else { return }
                self.stopVideo()
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.end() }
        })
        #endif
    }

    func useSession(_ connection: StandConnection, automaticVoice: Bool = false) {
        cleanup()
        self.connection = connection
        self.automaticVoice = automaticVoice
        configured = true
        serverName = connection.server.host ?? ""
        relayOnly = connection.relayOnly
        ended = false
        error = nil
    }

    func importFile(_ url: URL) {
        guard !joined, !waiting else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let values = try url.resourceValues(forKeys: [.fileSizeKey])
            guard (values.fileSize ?? 0) < 65536 else { throw StandError.invalidConfiguration }
            let config = try StandConnection.decode(Data(contentsOf: url), expectedRole: role)
            try IdentityStore.save(config)
            connection = config
            automaticVoice = false
            configured = true
            serverName = config.server.host ?? ""
            relayOnly = config.relayOnly
            ended = false
            error = nil
        } catch {
            self.error = "Не вдалося відкрити файл підключення."
        }
    }

    func forget() {
        end()
        IdentityStore.delete(role: role)
        connection = nil
        configured = false
        serverName = ""
    }

    func connect() {
        guard let connection, !joined, !waiting else { return }
        cleanup()
        operation = UUID()
        guardState = SessionGuard()
        videoConsent = VideoConsent()
        ended = false
        helperReady = false
        waiting = true
        timeline = SessionTimeline()
        timeline.record(.connecting)
        error = nil
        #if DEBUG
        if Silence.enabled {
            // Silent test sessions have no audio stream to keep the test devices awake.
            #if os(iOS)
            UIApplication.shared.isIdleTimerDisabled = true
            #else
            silentActivity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .idleDisplaySleepDisabled],
                                                                   reason: "Poruch silent conversation check")
            #endif
        }
        #endif
        signaling.connect(connection)
    }

    func readyOrStart() {
        guard joined, !conversationStarted, !preparingVoice, let connection else { return }
        if role == .recipient && !helperReady { return }
        let current = operation
        error = nil
        preparingVoice = true
        if Silence.enabled {
            // Беззвучна перевірка: сигнальний обмін без мікрофона, аудіосеансу й WebRTC.
            signaling.send(Signal(role == .helper ? "ready" : "start"))
            return
        }
        Task {
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            guard operation == current, joined, !guardState.ended else { return }
            guard granted else {
                preparingVoice = false
                error = "Мікрофон не дозволено. Увімкніть доступ у системних налаштуваннях або скористайтесь звичайним дзвінком."
                return
            }
            do {
                #if os(iOS)
                let audio = AVAudioSession.sharedInstance()
                try audio.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
                try audio.setActive(true)
                #endif
                if media == nil { installMedia(connection) }
                signaling.send(Signal(role == .helper ? "ready" : "start"))
            } catch {
                fail("Не вдалося увімкнути звук. Спробуйте ще раз.")
            }
        }
    }

    private func installMedia(_ config: StandConnection) {
        let value = MediaSession(connection: config)
        let current = operation
        media = value
        value.onSignal = { [weak self] signal in
            guard let self, self.operation == current, !self.guardState.ended else { return }
            self.signaling.send(signal)
        }
        value.onError = { [weak self] in
            guard let self, self.operation == current, !self.guardState.ended else { return }
            self.fail("Не вдалося з’єднатися. Спробуйте ще раз.")
        }
        value.onState = { [weak self] state in
            guard let self, self.operation == current, !self.guardState.ended else { return }
            switch state {
            case .connected:
                self.mediaFailureTimer?.invalidate()
                self.mediaFailureTimer = nil
                self.mediaConnected = true
                self.timeline.record(.voiceConnected)
                self.signaling.send(Signal("connected"))
            case .disconnected:
                self.mediaConnected = false
                self.end()
                self.error = "Зв’язок перервався. Попросіть допомогу ще раз."
            case .failed, .closed:
                self.fail("Розмову завершено.")
            default: break
            }
        }
        value.onRemoteVideo = { [weak self] track in
            guard let self, self.operation == current, !self.guardState.ended else { return }
            self.remoteVideo = track
        }
        value.onFrame = { [weak self] in
            guard let self, self.operation == current, self.sharing, !self.guardState.ended else { return }
            self.lastFrame = ProcessInfo.processInfo.systemUptime
            if !self.firstFrameReceived {
                if self.videoMode == .screen {
                    self.timeline.record(.firstFrame)
                    self.signaling.send(Signal("screenVisible", epoch: self.guardState.shareEpoch))
                }
                self.firstFrameReceived = true
            }
            if self.screenStale { self.screenStale = false }
        }
        value.onAnnotation = { [weak self] data in
            guard let self, self.operation == current, self.role == .recipient,
                  self.sharing, self.videoMode != .none,
                  let packet = try? JSONDecoder().decode(AnnotationPacket.self, from: data),
                  packet.isValid(role: .helper, activeEpoch: self.guardState.shareEpoch, videoActive: true),
                  Self.validAnnotationImage(packet.image) else { return }
            self.receivedAnnotation = packet
        }
        value.onAnnotationFailure = { [weak self] in
            guard let self, self.operation == current, !self.guardState.ended else { return }
            self.error = "Підказку не надіслано. Спробуйте ще раз."
        }
    }

    private func receive(_ signal: Signal) {
        guard guardState.receive(signal) else { return }
        switch signal.type {
        case "joined":
            timeline.record(.joined)
            joined = true
            waiting = false
            if automaticVoice && role == .helper { readyOrStart() }
        case "helperReady":
            helperReady = true
            if automaticVoice && role == .recipient { readyOrStart() }
        case "started":
            if Silence.enabled {
                conversationStarted = true
                conversationBeganAt = .now
                mediaConnected = true
                timeline.record(.conversationStarted)
                signaling.send(Signal("connected"))
                return
            }
            guard media != nil else { fail("Не вдалося увімкнути звук. Спробуйте ще раз."); return }
            conversationStarted = true
            conversationBeganAt = .now
            videoConsent.beginConversation()
            timeline.record(.conversationStarted)
            media?.start()
            mediaFailureTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: false) { [weak self] _ in
                Task { @MainActor in
                    guard let self, !self.mediaConnected else { return }
                    self.fail("Не вдалося підключити голос. Перевірте мережу й попросіть допомогу ще раз.")
                }
            }
        case "offer", "answer", "candidate": media?.handle(signal)
        case "shareRequested": shareRequested = true
        case "cameraRequested":
            cameraRequested = true
            #if os(iOS)
            if automaticVoice && !Self.recipientCameraEnabled { declineCamera() }
            #endif
        case "shareDeclined": shareRequested = false
        case "screenVisible":
            if role == .recipient && localCaptureActive && videoMode == .screen && signal.epoch == nextEpoch {
                remoteScreenVisible = true
            }
        case "cameraDeclined": cameraRequested = false
        case "shareStarted":
            shareRequested = false
            cameraRequested = false
            if role == .recipient && (!localCaptureActive || signal.epoch != nextEpoch) {
                signaling.send(Signal("shareStopped", epoch: signal.epoch))
                return
            }
            sharing = true
            videoMode = .screen
            #if os(macOS)
            media?.setRemoteVideoAllowed(true)
            #endif
            timeline.record(.screenStarted)
            firstFrameReceived = false
            screenStale = false
            lastFrame = ProcessInfo.processInfo.systemUptime
            startFrameTimer()
        case "cameraStarted":
            cameraRequested = false
            shareRequested = false
            if role == .recipient && (!localCaptureActive || signal.epoch != nextEpoch || videoConsent.mode != .camera) {
                signaling.send(Signal("shareStopped", epoch: signal.epoch))
                return
            }
            sharing = true
            videoMode = .camera
            #if os(macOS)
            media?.setRemoteVideoAllowed(true)
            #endif
            timeline.record(.cameraStarted)
            firstFrameReceived = false
            screenStale = false
            lastFrame = ProcessInfo.processInfo.systemUptime
            startFrameTimer()
        case "shareStopped", "cameraStopped":
            if sharing { timeline.record(signal.type == "cameraStopped" ? .cameraStopped : .screenStopped) }
            sharing = false
            remoteScreenVisible = false
            videoMode = .none
            #if os(macOS)
            media?.setRemoteVideoAllowed(false)
            #endif
            media?.clearFrozenFrame()
            clearAnnotation()
            firstFrameReceived = false
            screenStale = false
            frameTimer?.invalidate()
        case "ended":
            cleanup()
            ended = true
        default: break
        }
    }

    func toggleMute() {
        guard conversationStarted else { return }
        muted.toggle()
        media?.setMuted(muted)
    }

    func requestScreenSharing() {
        guard role == .helper, mediaConnected, !sharing, !shareRequested, !cameraRequested else { return }
        signaling.send(Signal("requestShare"))
    }

    func requestCamera() {
        guard role == .helper, mediaConnected, !sharing, !shareRequested, !cameraRequested else { return }
        signaling.send(Signal("requestCamera"))
    }

    func declineCamera() {
        guard role == .recipient, cameraRequested else { return }
        signaling.send(Signal("declineCamera"))
        cameraRequested = false
    }

    func declineScreenSharing() {
        guard role == .recipient, shareRequested else { return }
        signaling.send(Signal("declineShare"))
        shareRequested = false
    }

    func showScreen() {
        #if os(iOS)
        guard !Silence.enabled, role == .recipient, mediaConnected, !sharing, !selectingScreen, !guardState.ended,
              let epoch = videoConsent.request(.screen) else { return }
        nextEpoch = epoch
        let target = media
        capture.onSample = { [weak target] sample in target?.push(sample, epoch: epoch) }
        selectingScreen = true
        error = nil
        capture.present()
        #endif
    }

    func stopScreen() {
        #if os(iOS)
        guard videoMode == .screen || selectingScreen || videoConsent.mode == .screen else { return }
        stopVideo()
        #endif
    }

    func startCamera() {
        #if os(iOS)
        guard (!automaticVoice || Self.recipientCameraEnabled), !Silence.enabled,
              role == .recipient, mediaConnected, cameraRequested, !sharing, !cameraStarting, !guardState.ended,
              let epoch = videoConsent.request(.camera) else { return }
        nextEpoch = epoch
        cameraStarting = true
        error = nil
        let current = operation
        Task { [weak self] in
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            self?.finishCameraAuthorization(granted, operation: current, epoch: epoch)
        }
        #endif
    }

    #if os(iOS)
    private func finishCameraAuthorization(_ granted: Bool, operation current: UUID, epoch: Int) {
        guard operation == current, nextEpoch == epoch, !guardState.ended, cameraStarting else { return }
        guard granted else {
            cameraStarting = false
            videoConsent.stop()
            signaling.send(Signal("declineCamera"))
            cameraRequested = false
            error = "Камеру не дозволено. Розмова може тривати без відео."
            return
        }
        camera.onSample = { [weak target = media] sample in target?.push(sample, epoch: epoch) }
        camera.onStarted = { [weak self] running in self?.finishCameraStart(running, operation: current, epoch: epoch) }
        do { try camera.start() }
        catch { cameraStartFailed() }
    }

    private func finishCameraStart(_ running: Bool, operation current: UUID, epoch: Int) {
        guard operation == current, nextEpoch == epoch, cameraStarting, !guardState.ended else { camera.stop(); return }
        guard running, videoConsent.activate(.camera, epoch: epoch) else { cameraStartFailed(); return }
        localCaptureActive = true
        cameraStarting = false
        videoMode = .camera
        sharing = true
        media?.enableScreen(epoch: epoch)
        signaling.send(Signal("cameraStarted", epoch: epoch))
    }

    private func cameraStartFailed() {
        camera.stop()
        videoConsent.stop()
        cameraStarting = false
        cameraRequested = false
        signaling.send(Signal("declineCamera"))
        error = "Не вдалося увімкнути камеру. Розмова може тривати."
    }
    #endif

    func stopVideo() {
        #if os(iOS)
        let wasStartingOrActive = localCaptureActive || sharing || selectingScreen || cameraStarting
        if selectingScreen && !localCaptureActive { declineScreenSharing() }
        if cameraStarting && !localCaptureActive { signaling.send(Signal("declineCamera")); cameraRequested = false }
        localCaptureActive = false
        media?.disableScreen()
        media?.clearFrozenFrame()
        capture.stop()
        camera.stop()
        videoConsent.stop()
        if wasStartingOrActive {
            if videoMode == .camera { timeline.record(.cameraStopped) }
            else if videoMode == .screen { timeline.record(.screenStopped) }
            signaling.send(Signal("shareStopped", epoch: nextEpoch))
        }
        sharing = false
        remoteScreenVisible = false
        selectingScreen = false
        cameraStarting = false
        videoMode = .none
        clearAnnotation()
        #endif
    }

    #if os(macOS)
    func freezeAnnotation() {
        guard role == .helper, sharing, videoMode != .none, firstFrameReceived, !screenStale else { return }
        guard let image = media?.freezeFrame(), Self.validAnnotationImage(image) else {
            error = "Не вдалося зробити знімок екрана. Спробуйте ще раз."
            return
        }
        frozenAnnotation = AnnotationPacket(epoch: guardState.shareEpoch, image: image, marks: [])
    }

    func sendAnnotation(marks: [AnnotationMark]) {
        guard let frozenAnnotation else { return }
        let packet = AnnotationPacket(epoch: frozenAnnotation.epoch, image: frozenAnnotation.image, marks: marks)
        guard packet.isValid(role: .helper, activeEpoch: guardState.shareEpoch, videoActive: sharing),
              let data = try? JSONEncoder().encode(packet), media?.sendAnnotation(data) == true else {
            error = "Не вдалося надіслати підказку. Спробуйте ще раз, поки екран показується."
            return
        }
        self.frozenAnnotation = nil
    }
    #endif

    func clearAnnotation() {
        frozenAnnotation = nil
        receivedAnnotation = nil
    }

    private static func validAnnotationImage(_ data: Data) -> Bool {
        guard (1...90_000).contains(data.count),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.jpeg.identifier,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return false }
        return (1...720).contains(width) && (1...720).contains(height)
    }

    func end() {
        guard !guardState.ended else { cleanup(); return }
        guardState.end()
        cleanupMedia()
        signaling.send(Signal("end"))
        // Allow the terminal message to be queued; local media is already closed.
        let current = operation
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, self.operation == current else { return }
            self.signaling.close()
        }
        joined = false
        waiting = false
        ended = true
    }

    private func fail(_ message: String) {
        end()
        error = message
    }

    private func cleanup() {
        signaling.close()
        cleanupMedia()
        joined = false
        waiting = false
    }

    private func cleanupMedia() {
        #if DEBUG
        #if os(iOS)
        if Silence.enabled { UIApplication.shared.isIdleTimerDisabled = false }
        #else
        if let silentActivity {
            ProcessInfo.processInfo.endActivity(silentActivity)
            self.silentActivity = nil
        }
        #endif
        #endif
        operation = UUID()
        #if os(iOS)
        capture.stop()
        camera.stop()
        #endif
        media?.close()
        if !timeline.entries.isEmpty { timeline.record(.mediaStopped) }
        media = nil
        localCaptureActive = false
        videoConsent.end()
        videoMode = .none
        cameraStarting = false
        cameraRequested = false
        clearAnnotation()
        remoteVideo = nil
        shareRequested = false
        sharing = false
        remoteScreenVisible = false
        selectingScreen = false
        conversationStarted = false
        conversationBeganAt = nil
        preparingVoice = false
        mediaConnected = false
        muted = false
        firstFrameReceived = false
        screenStale = false
        frameTimer?.invalidate()
        frameTimer = nil
        mediaFailureTimer?.invalidate()
        mediaFailureTimer = nil
        #if os(iOS)
        if !Silence.enabled { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        #endif
    }

    private func startFrameTimer() {
        frameTimer?.invalidate()
        guard role == .helper else { return }
        frameTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.sharing else { return }
                let stale = ProcessInfo.processInfo.systemUptime - self.lastFrame > 3
                if self.screenStale != stale { self.screenStale = stale }
            }
        }
    }
}
