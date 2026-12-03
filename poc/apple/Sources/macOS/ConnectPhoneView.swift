import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PoruchCore

/// Показує QR для підключення iPhone з файлу recipient-enrollment.json або .url, створеного dev-backend.
struct ConnectPhoneView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var link: URL?
    @State private var host = ""
    @State private var importing = false
    @State private var problem: String?
    @State private var copied = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Підключити iPhone").font(Theme.font(34, relativeTo: .largeTitle, bold: true)).accessibilityAddTraits(.isHeader)
                if link == nil {
                    Text("Виберіть файл підключення, який ви отримали разом із «Поруч».")
                }
                PoruchAction(title: link == nil ? "Вибрати файл підключення" : "Вибрати інший файл",
                             symbol: "qrcode", kind: link == nil ? .primary : .secondary) { importing = true }
                if let problem { Text(problem).foregroundStyle(Theme.action).accessibilityLabel("Помилка. \(problem)") }
                if let link {
                    Text("Наведіть камеру iPhone на код, відкрийте «Поруч» і підтвердьте підключення.")
                    QRCodeView(text: link.absoluteString, level: "L")
                        .frame(width: 360, height: 360)
                        .clipShape(RoundedRectangle(cornerRadius: 18))
                        .frame(maxWidth: .infinity)
                        .padding(12)
                        .background(Theme.beige, in: RoundedRectangle(cornerRadius: Theme.radius))
                        .accessibilityLabel("QR-код для підключення iPhone")
                    PoruchAction(title: copied ? "Скопійовано" : "Скопіювати посилання") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(link.absoluteString, forType: .string)
                        copied = true
                    }
                    Text("Код діє 10 хвилин. Покажіть його лише близькій людині.").foregroundStyle(Theme.muted)
                }
                PoruchAction(title: "Закрити") { dismiss() }
            }
            .padding(24)
            .frame(maxWidth: 560, alignment: .leading)
        }
        .frame(minWidth: 520, minHeight: 520)
        .modifier(PoruchSurface())
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let url): load(url)
            case .failure: problem = "Не вдалося відкрити файл. Виберіть файл ще раз."
            }
        }
        .onAppear {
            #if DEBUG
            if let dir = ProcessInfo.processInfo.environment["PORUCH_ENROLL_DIR"] {
                load(URL(fileURLWithPath: dir).appendingPathComponent("recipient-enrollment.url"))
            }
            #endif
        }
    }

    private func load(_ url: URL) {
        copied = false
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            guard ((try url.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0) < 65_536 else { throw StandError.invalidConfiguration }
            let data = try Data(contentsOf: url)
            let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let configuration: FamilyConfiguration
            if text.hasPrefix("poruch://"), let parsed = URL(string: text) {
                configuration = try RecipientEnrollment.decode(parsed)
            } else {
                configuration = try RecipientEnrollment.decode(data)
            }
            link = try RecipientEnrollment.link(for: configuration)
            host = configuration.api.host ?? ""
            problem = nil
        } catch {
            link = nil
            problem = "Цей файл не підходить. Виберіть новий файл підключення."
        }
    }
}
