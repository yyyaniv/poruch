@preconcurrency import AVFoundation
import CoreMedia

@MainActor
final class CameraCaptureService: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    var onSample: ((CMSampleBuffer) -> Void)?
    var onStarted: ((Bool) -> Void)?
    private var session: AVCaptureSession?
    private var generation = UUID()
    var previewSession: AVCaptureSession? { session }
    private let queue = DispatchQueue(label: "ua.poruch.camera.frames")
    private let gate = NSLock()
    private nonisolated(unsafe) var sink: ((CMSampleBuffer) -> Void)?
    private nonisolated(unsafe) var active = false

    func start() throws {
        guard session == nil else { return }
        let capture = AVCaptureSession()
        capture.sessionPreset = .vga640x480
        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: camera), capture.canAddInput(input) else {
            throw CameraError.unavailable
        }
        capture.addInput(input)
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        guard capture.canAddOutput(output) else { throw CameraError.unavailable }
        capture.addOutput(output)
        output.setSampleBufferDelegate(self, queue: queue)
        gate.lock(); sink = onSample; active = true; gate.unlock()
        let current = UUID()
        generation = current
        session = capture
        queue.async { [weak self] in
            guard let self else { return }
            self.gate.lock(); let shouldStart = self.active; self.gate.unlock()
            if shouldStart { capture.startRunning() }
            Task { @MainActor [weak self] in
                guard let self, self.generation == current, self.session === capture else { return }
                self.onStarted?(capture.isRunning)
            }
        }
    }

    func stop() {
        generation = UUID()
        gate.lock(); sink = nil; active = false; gate.unlock()
        guard let capture = session else { return }
        session = nil
        for output in capture.outputs.compactMap({ $0 as? AVCaptureVideoDataOutput }) {
            output.setSampleBufferDelegate(nil, queue: nil)
        }
        queue.async { capture.stopRunning() }
        onStarted = nil
        onSample = nil
    }

    nonisolated func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        gate.lock(); defer { gate.unlock() }
        sink?(sampleBuffer)
    }
}

private enum CameraError: Error { case unavailable }
