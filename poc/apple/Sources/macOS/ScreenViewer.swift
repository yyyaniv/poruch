import SwiftUI
import AppKit
import WebRTC

/// All navigation is local to the viewer; no input is sent to the iPhone.
struct ScreenViewer: View {
    let track: RTCVideoTrack
    @State private var zoom: CGFloat = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack { controls }
                VStack(alignment: .leading, spacing: 8) { controls }
            }
            ZoomableVideo(track: track, zoom: $zoom)
                .frame(minHeight: 360, idealHeight: 520)
                .accessibilityLabel("Екран iPhone. Прокручуйте, щоб переміщатися.")
            Text("Зведіть або розведіть пальці на трекпаді, щоб змінити масштаб.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var controls: some View {
        Button("Вписати") { zoom = 1 }.accessibilityHint("Показати весь екран iPhone")
        Button("Зменшити", systemImage: "minus.magnifyingglass") { zoom = max(1, zoom - 0.5) }
            .disabled(zoom <= 1)
        Text("\(Int(zoom * 100)) %").monospacedDigit().accessibilityLabel("Масштаб \(Int(zoom * 100)) відсотків")
        Button("Збільшити", systemImage: "plus.magnifyingglass") { zoom = min(4, zoom + 0.5) }
            .disabled(zoom >= 4)
    }
}

private struct ZoomableVideo: NSViewRepresentable {
    let track: RTCVideoTrack
    @Binding var zoom: CGFloat

    func makeNSView(context: Context) -> VideoScrollView {
        let view = VideoScrollView()
        view.video.delegate = context.coordinator
        context.coordinator.view = view
        context.coordinator.zoomChanged = { zoom = $0 }
        track.add(view.video)
        context.coordinator.track = track
        view.zoomChanged = { [weak coordinator = context.coordinator] value in coordinator?.zoomChanged?(value) }
        return view
    }

    func updateNSView(_ view: VideoScrollView, context: Context) {
        context.coordinator.zoomChanged = { zoom = $0 }
        if context.coordinator.track !== track {
            context.coordinator.track?.remove(view.video)
            view.video.renderFrame(nil)
            view.videoSize = .zero
            context.coordinator.track = track
            track.add(view.video)
        }
        if abs(view.magnification - zoom) > 0.01 {
            let center = view.contentView.bounds.center
            view.setMagnification(zoom, centeredAt: center)
        }
    }

    static func dismantleNSView(_ view: VideoScrollView, coordinator: Coordinator) {
        coordinator.track?.remove(view.video)
        view.video.delegate = nil
        view.video.renderFrame(nil)
        view.zoomChanged = nil
        coordinator.zoomChanged = nil
        coordinator.view = nil
        coordinator.track = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator: NSObject, RTCVideoViewDelegate {
        weak var view: VideoScrollView?
        var track: RTCVideoTrack?
        var zoomChanged: ((CGFloat) -> Void)?
        func videoView(_ videoView: RTCVideoRenderer, didChangeVideoSize size: CGSize) {
            DispatchQueue.main.async { [weak self] in
                guard let self, let view = self.view else { return }
                view.videoSize = size
            }
        }
    }
}

private final class VideoScrollView: NSScrollView {
    let video = RTCMTLNSVideoView(frame: .zero)
    var zoomChanged: ((CGFloat) -> Void)?
    var videoSize: CGSize = .zero {
        didSet {
            guard videoSize != oldValue else { return }
            // A rotated/replaced stream starts fitted, without a stale cropped viewport.
            magnification = 1
            needsLayout = true
            zoomChanged?(1)
        }
    }
    private let canvas = NSView()
    private var zoomObservation: NSKeyValueObservation?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        drawsBackground = false
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        allowsMagnification = true
        minMagnification = 1
        maxMagnification = 4
        documentView = canvas
        canvas.addSubview(video)
        zoomObservation = observe(\.magnification, options: [.new]) { [weak self] _, change in
            guard let value = change.newValue else { return }
            DispatchQueue.main.async { [weak self] in self?.zoomChanged?(value) }
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let size = contentSize
        guard size.width > 0, size.height > 0 else { return }
        canvas.setFrameSize(size)
        guard videoSize.width > 0, videoSize.height > 0 else { video.frame = canvas.bounds; return }
        let scale = min(size.width / videoSize.width, size.height / videoSize.height)
        let fitted = CGSize(width: videoSize.width * scale, height: videoSize.height * scale)
        video.frame = CGRect(x: (size.width - fitted.width) / 2, y: (size.height - fitted.height) / 2,
                             width: fitted.width, height: fitted.height)
    }
}

private extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}
