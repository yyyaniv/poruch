import SwiftUI
import PoruchCore

/// Entirely synthetic; no family, signaling, capture, or permission object is constructed.
struct TrainingView: View {
    @State private var flow = TrainingFlow()
    @State private var declined = false
    @State private var camera = false
    @AppStorage("poruch.largerText") private var largerText = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Тренування")
                    .font(Theme.font(14, relativeTo: .callout, bold: true))
                    .foregroundStyle(Theme.tealInk)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Theme.tealSurface, in: Capsule())
                Text("Як це працює").font(Theme.font(34, relativeTo: .largeTitle, bold: true)).accessibilityAddTraits(.isHeader)
                Text("Потренуйтеся без поспіху — ніхто з близьких не отримає запит.")
                Image(systemName: symbol).font(.system(size: 100)).frame(maxWidth: .infinity, minHeight: 140)
                    .accessibilityLabel(illustration)
                Text(illustration).font(Theme.font(largerText ? 26 : 22, relativeTo: .title2, bold: true))
                switch flow.step {
                case .request:
                    Button("Попросити допомогу") { flow.advance() }.buttonStyle(.borderedProminent)
                case .helper:
                    Text("Коли ви попросите допомоги, один із близьких може прийняти запит або відповісти «Зараз не можу».")
                    Button("Далі") { flow.advance() }
                case .consent:
                    Text("Спершу ви просто говорите. Якщо близька людина попросить показати екран, ви самі вирішуєте — погодитися чи ні.")
                    Button("Показати екран") { declined = false; flow.advance() }
                    Button("Не зараз") { declined = true; flow.advance() }
                case .video:
                    if declined { Text("Нічого страшного — розмова триває голосом.") }
                    else {
                        Text("Близька людина бачить ваш екран і підказує, куди натиснути. Зупинити показ можна будь-коли.")
                    }
                    Button(declined ? "Далі" : "Зупинити показ") { flow.advance() }
                case .stop:
                    Text("Готово! Кнопка «Завершити допомогу» одразу закінчує розмову.")
                }
                Button("Почати спочатку") { flow.reset(); declined = false; camera = false }
                Button("Закрити") { dismiss() }
            }
            .padding(24).frame(maxWidth: 680, alignment: .leading)
        }
        .font(largerText ? .title2 : .body)
        .modifier(PoruchSurface())
        .buttonStyle(.bordered).controlSize(.large)
        .onDisappear { SpeechPrompts.shared.stop() }
    }

    private var symbol: String {
        switch flow.step {
        case .request: "hand.raised.fill"
        case .helper: "person.2.fill"
        case .consent: "checkmark.shield.fill"
        case .video: declined ? "video.slash.fill" : camera ? "camera.fill" : "iphone.gen3"
        case .stop: "stop.circle.fill"
        }
    }
    private var illustration: String {
        switch flow.step {
        case .request: "Крок 1. Натисніть «Попросити допомогу»."
        case .helper: "Крок 2. Хтось із близьких відповідає."
        case .consent: "Крок 3. Ви вирішуєте, чи показати екран."
        case .video: declined ? "Крок 4. Розмова голосом." : "Крок 4. Ви показуєте екран."
        case .stop: "Крок 5. Допомогу завершено."
        }
    }
}
