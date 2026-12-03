import SwiftUI
import UniformTypeIdentifiers
import PoruchCore

struct SetupView: View {
    @ObservedObject var model: FamilyModel
    @StateObject private var readiness = SetupReadiness()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var importing = false
    @State private var inviteText = ""

    private var connectedFamily: Bool { model.hasConfirmedFamily }
    private var step: Int { !model.configured ? 1 : !connectedFamily ? 2 : 3 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Крок \(step) із 3")
                    .font(Theme.font(14, relativeTo: .callout, bold: true))
                    .foregroundStyle(Theme.tealInk)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Theme.tealSurface, in: Capsule())
                Text("Налаштуємо разом")
                    .font(Theme.font(37, relativeTo: .largeTitle, bold: true))
                    .accessibilityAddTraits(.isHeader)
                Text("Перший раз пройдіть ці кроки з близькою людиною. Потім допомогу можна попросити однією кнопкою.")
                if !model.configured {
                    Text("1. Підключення").font(Theme.font(23, relativeTo: .title2, bold: true))
                    if model.role == .recipient {
                        Text("Попросіть близьку людину відкрити «Поруч» на своєму Mac і натиснути «Підключити iPhone».")
                        Text("Потім наведіть камеру iPhone на QR-код, торкніться посилання й натисніть «Підключитися».")
                    } else {
                        #if os(macOS)
                        Text("Відкрийте файл підключення, який ви отримали разом із «Поруч». Потім підключіть iPhone близької людини.")
                        Button("Вибрати файл підключення") { importing = true }.buttonStyle(.borderedProminent)
                        #endif
                    }
                    #if os(macOS)
                    Text("Не передавайте цей файл стороннім.").font(.callout).foregroundStyle(Theme.muted)
                    #endif
                } else {
                    Label(model.snapshot.map { "Підключено: \($0.device.name)" } ?? "Підключено", systemImage: "checkmark.circle")
                    if !connectedFamily {
                        Text("2. Ваше сімейне коло").font(Theme.font(23, relativeTo: .title2, bold: true))
                        if model.role == .helper, let snapshot = model.snapshot, snapshot.families.isEmpty {
                            Button("Створити сімейне коло") { Task { await model.createFamily() } }
                        }
                        if let family = model.snapshot?.families.first(where: { !$0.pendingConfirmation && $0.ownerId == nil }), model.role == .helper {
                            Text("Запросіть близьку людину. Вона побачить ваше ім’я на iPhone і підтвердить запрошення.")
                            Button("Створити запрошення для iPhone") { Task { await model.createInvite(family.id) } }
                        }
                        if let invite = model.invite {
                            Text("Відскануйте код камерою iPhone. Запрошення діє 10 хвилин.")
                            InviteCodeView(token: invite.token)
                        }
                        TextField("Вставте посилання із запрошення", text: $inviteText).textFieldStyle(.roundedBorder)
                            .autocorrectionDisabled()
                        Button("Продовжити") { Task { await model.previewInvite(inviteText) } }
                            .disabled(inviteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        if let preview = model.preview {
                            TrustCard(preview: preview) { Task { await model.claimInvite() } }
                        }
                        if model.snapshot?.families.contains(where: \.pendingConfirmation) == true {
                            Text("Чекаємо підтвердження на iPhone. Попросіть близьку людину відкрити «Мої помічники».")
                        }
                    } else {
                        Label("Сімейне коло готове", systemImage: "checkmark.circle")
                        Text("3. Перевірка перед першою розмовою").font(Theme.font(23, relativeTo: .title2, bold: true))
                        Text("Мікрофон").font(Theme.font(17, relativeTo: .headline, bold: true))
                        Text(readiness.microphoneSummary)
                        if readiness.microphone == .notDetermined {
                            Button("Дозволити мікрофон") { Task { await readiness.requestMicrophone() } }
                        } else if readiness.microphone != .authorized {
                            Button("Відкрити налаштування") { SetupReadiness.openSettings() }
                        }
                        #if os(macOS)
                        Text("Сповіщення").font(Theme.font(17, relativeTo: .headline, bold: true))
                        Text(readiness.notificationSummary)
                        Button("Увімкнути сповіщення") { Task { await model.enableNotifications(); await readiness.refresh() } }
                        if !readiness.notificationsAllowed {
                            Button("Відкрити системні налаштування") { SetupReadiness.openNotificationSettings() }
                            Text("У розділі «Сповіщення» виберіть «Поруч» і дозвольте сповіщення.").font(.callout)
                        }
                        #else
                        Text("Звичайний дзвінок").font(Theme.font(17, relativeTo: .headline, bold: true))
                        Text("Якщо ніхто не відповість, «Поруч» запропонує подзвонити на цей номер. Можна пропустити.")
                        TextField("Номер телефону близької людини", text: $model.fallbackNumber)
                            .textFieldStyle(.roundedBorder).keyboardType(.phonePad)
                        if model.fallbackNumberIsInvalid {
                            Text("Перевірте номер телефону.")
                                .foregroundStyle(Theme.action)
                                .accessibilityLabel("Помилка. Перевірте номер телефону.")
                        }
                        #endif
                        Text("Пробна розмова").font(Theme.font(17, relativeTo: .headline, bold: true))
                        Text("Спробуйте разом: на iPhone натисніть «Попросити допомогу», а на Mac — «Відповісти». Переконайтеся, що ви чуєте одне одного.")
                        PoruchAction(title: "Готово", kind: .primary, fillsWidth: true) {
                            model.completeSetup()
                            dismiss()
                        }
                            .disabled(readiness.microphone != .authorized || model.offline)
                    }
                }
                if model.offline { Text("Немає з’єднання. Перевірте інтернет і натисніть «Оновити».") }
                if let error = model.error { Text(error).foregroundStyle(Theme.action).accessibilityLabel("Помилка. \(error)") }
                if model.busy { ProgressView() }
                if model.offline || model.error != nil {
                    Button("Оновити") { Task { await model.refresh(); await readiness.refresh() } }
                }
                Button("Продовжити пізніше") { dismiss() }
            }.padding(Theme.inset).frame(maxWidth: 680, alignment: .leading)
                .disabled(model.busy)
        }
        .frame(minWidth: 300, idealWidth: 600, minHeight: 400, idealHeight: 650)
        .modifier(PoruchSurface())
        .buttonStyle(.glass).controlSize(.large)
        #if os(macOS)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url): Task { await model.importFile(url) }
            case .failure: model.reportImportFailure()
            }
        }
        #endif
        .task { await readiness.refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await readiness.refresh(); await model.refresh() } }
        }
        .onChange(of: model.pendingInviteText) { _, value in if let value { inviteText = value } }
        .onAppear { inviteText = model.pendingInviteText ?? "" }
    }
}

struct InviteCodeView: View {
    let token: String
    private var link: String { "poruch://invite?token=\(token)" }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            QRCodeView(text: link).frame(width: 180, height: 180)
                .accessibilityLabel("QR-код одноразового запрошення")
            ShareLink("Надіслати запрошення", item: link)
        }
    }
}
