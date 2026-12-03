import SwiftUI
import ImageIO
import PoruchCore

struct AnnotationView: View {
    let packet: AnnotationPacket
    let editable: Bool
    let onSend: (([AnnotationMark]) -> Void)?
    let onDismiss: () -> Void
    @State private var marks: [AnnotationMark] = []
    @State private var draft: [AnnotationPoint] = []

    private var dimensions: CGSize {
        guard let source = CGImageSourceCreateWithData(packet.image as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return CGSize(width: 1, height: 1) }
        return CGSize(width: width, height: height)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(editable ? "Покажіть, куди натиснути" : "Натисніть тут")
                .font(.headline).accessibilityAddTraits(.isHeader)
            Text(editable ? "Обведіть потрібне місце на знімку екрана й надішліть підказку." : "Це підказка. Натисніть у цьому місці на своєму екрані.")
                .foregroundStyle(Theme.muted)
            GeometryReader { geometry in
                let scale = min(geometry.size.width / dimensions.width, geometry.size.height / dimensions.height)
                let size = CGSize(width: dimensions.width * scale, height: dimensions.height * scale)
                ZStack {
                    #if os(iOS)
                    if let picture = UIImage(data: packet.image) { Image(uiImage: picture).resizable().frame(width: size.width, height: size.height) }
                    #else
                    if let picture = NSImage(data: packet.image) { Image(nsImage: picture).resizable().frame(width: size.width, height: size.height) }
                    #endif
                    Canvas { context, canvasSize in
                        for mark in (editable ? marks : packet.marks) {
                            draw(mark.points, context: &context, size: canvasSize)
                        }
                        if editable { draw(draft, context: &context, size: canvasSize) }
                    }
                    .frame(width: size.width, height: size.height)
                    .contentShape(Rectangle())
                    .gesture(editable ? DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard marks.count < 24, draft.count < 256, size.width > 0, size.height > 0 else { return }
                            let point = AnnotationPoint(x: Double(value.location.x / size.width), y: Double(value.location.y / size.height))
                            if point.isValid { draft.append(point) }
                        }
                        .onEnded { _ in
                            if !draft.isEmpty { marks.append(AnnotationMark(points: draft)) }
                            draft = []
                        } : nil)
                    .accessibilityLabel(editable ? "Знімок екрана для позначок" : "Знімок екрана з підказкою")
                    .accessibilityHint(editable ? "Обведіть місце вказівником або скористайтеся кнопкою «Обвести центр»." : "Натисніть у позначеному місці на своєму екрані.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(height: 420)
            if editable {
                Button("Обвести центр") {
                    guard marks.count < 24 else { return }
                    let points = (0...24).map { index in
                        let angle = Double(index) * .pi * 2 / 24
                        return AnnotationPoint(x: 0.5 + 0.15 * cos(angle), y: 0.5 + 0.15 * sin(angle))
                    }
                    marks.append(AnnotationMark(points: points))
                }
                Button("Стерти") { marks = []; draft = [] }
                Button("Надіслати підказку") { onSend?(marks) }
                    .buttonStyle(.borderedProminent)
                    .disabled(marks.isEmpty)
            }
            Button(editable ? "Скасувати" : "Зрозуміло") { onDismiss() }
        }
        .onChange(of: packet.epoch) { _, _ in marks = []; draft = [] }
        .onChange(of: packet.image) { _, _ in marks = []; draft = [] }
    }

    private func draw(_ points: [AnnotationPoint], context: inout GraphicsContext, size: CGSize) {
        guard let first = points.first else { return }
        var path = Path()
        path.move(to: CGPoint(x: first.x * size.width, y: first.y * size.height))
        if points.count == 1 {
            path.addEllipse(in: CGRect(x: first.x * size.width - 5, y: first.y * size.height - 5, width: 10, height: 10))
        } else {
            for point in points.dropFirst() { path.addLine(to: CGPoint(x: point.x * size.width, y: point.y * size.height)) }
        }
        context.stroke(path, with: .color(.yellow), style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
        context.stroke(path, with: .color(.black), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
    }
}
