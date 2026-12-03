import SwiftUI
import UniformTypeIdentifiers
import CoreImage.CIFilterBuiltins
import PoruchCore

struct FamilyView: View {
    @ObservedObject var model: FamilyModel
    @State private var settingsImporting = false
    @State private var inviteText = ""
    @State private var setupPresented = false
    @State private var trainingPresented = false
    @State private var accessibilityPresented = false
    @State private var familySettingsPresented = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var confirmLogout = false
    @State private var connectPhonePresented = false
    @State private var revokeTarget: Revocation?
    @Environment(\.scenePhase) private var scenePhase
    #if DEBUG && os(macOS)
    @Environment(\.poruchOffscreenCapture) private var offscreenCapture
    #endif

    var body: some View {
        Group {
            #if os(macOS)
            helperWorkspace
            #else
            if model.activeSessionId != nil {
                FamilyMediaView(model: model, media: model.media)
            } else {
                RecipientHome(model: model, setup: { setupPresented = true }) { options }
            }
            #endif
        }
        .modifier(PoruchSurface())
        .animation(reduceMotion ? nil : Theme.transition, value: model.activeSessionId)
        .sheet(isPresented: $familySettingsPresented) {
            ScrollView {
                familySettings
                    .padding(Theme.inset)
                    .frame(maxWidth: 600, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            .modifier(PoruchSurface())
            #if os(macOS)
            .frame(width: 520, height: 530)
            #endif
        }
        .sheet(isPresented: $setupPresented) { SetupView(model: model) }
        .sheet(isPresented: $trainingPresented) { TrainingView() }
        #if os(macOS)
        .sheet(isPresented: $connectPhonePresented) { ConnectPhoneView() }
        #if DEBUG
        .onAppear {
            if ProcessInfo.processInfo.environment["PORUCH_ENROLL_DIR"] != nil,
               ProcessInfo.processInfo.environment["PORUCH_AUTOTEST_DIR"] == nil { connectPhonePresented = true }
        }
        #endif
        #endif
        .sheet(isPresented: $accessibilityPresented) { AccessibilitySettingsView() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active && model.configured { Task { await model.refresh() } }
            if phase != .active { SpeechPrompts.shared.stop() }
        }
        #if os(iOS)
        .onChange(of: model.snapshot?.revision) { _, _ in announceRequest() }
        .sheet(isPresented: Binding(get: { model.incomingEnrollment != nil },
                                    set: { if !$0 { model.dismissEnrollment() } })) {
            ConsentCard(symbol: "person.badge.shield.checkmark",
                        title: "Підключити iPhone?",
                        detail: "Підключайтеся лише за QR-кодом близької людини, якій ви довіряєте.",
                        note: model.configured ? "Нове підключення замінить попереднє." : nil,
                        confirm: "Підключитися",
                        onConfirm: { Task { await model.confirmEnrollment() } },
                        onCancel: { model.dismissEnrollment() })
        }
        #endif
        .onOpenURL { url in
            if url.scheme == "poruch", url.host == "enroll" { model.previewEnrollment(url); return }
            guard url.scheme == "poruch",url.host == "invite",
                  let token = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems?.first(where:{$0.name=="token"})?.value else { return }
            inviteText = token
            model.receiveInvite(token)
            if !model.hasConfirmedFamily { setupPresented = true }
            if model.configured { Task { await model.previewInvite(token) } }
        }
    }

    #if os(iOS)
    private func announceRequest() {
        guard let family = model.snapshot?.families.first(where: {
            !$0.pendingConfirmation && $0.helpers.contains(where: \.confirmed)
        }), let request = family.requests.first else { return }
        if request.state == "pending" {
            SpeechPrompts.shared.say("Запит надіслано. Чекаємо, хто з близьких відповість.", key: "pending-\(request.id)")
        } else if request.state == "accepted", let session = family.sessions.first(where: { $0.requestId == request.id }) {
            let name = family.helpers.first { $0.id == session.helperId }?.name ?? "Помічник"
            SpeechPrompts.shared.say("\(name) відповідає. Зараз ви почуєте голос.", key: "accepted-\(request.id)")
        }
    }
    #endif

    @ViewBuilder private var options: some View {
        #if DEBUG && os(macOS)
        if offscreenCapture {
            optionsIcon.modifier(GlassSurface(shape: Circle()))
        } else {
            optionsMenu
        }
        #else
        optionsMenu
        #endif
    }

    private var optionsIcon: some View {
        Image(systemName: "ellipsis")
            .font(.system(size: 19, weight: .semibold))
            .foregroundStyle(Theme.ink)
            .frame(width: Theme.touchTarget, height: Theme.touchTarget)
            .contentShape(Rectangle())
    }

    private var optionsMenu: some View {
        Menu {
            Button(model.role == .recipient ? "Мої помічники" : "Сімейне коло", systemImage: "person.2") { familySettingsPresented = true }
            Button("Налаштування", systemImage: "gearshape") { setupPresented = true }
            Button("Зручність читання", systemImage: "textformat.size") { accessibilityPresented = true }
            Button("Як це працює", systemImage: "questionmark.circle") { trainingPresented = true }
            if model.canCallFallback {
                Button("Подзвонити звичайно", systemImage: "phone") { Task { await model.callFallback() } }
            }
            #if os(macOS)
            Button("Увімкнути сповіщення", systemImage: "bell") { Task { await model.enableNotifications() } }
            #endif
        } label: {
            optionsIcon
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .modifier(GlassSurface(shape: Circle(), interactive: true))
        .fixedSize()
        .accessibilityLabel("Меню")
    }

    private var familySettings: some View {
        VStack(alignment: .leading, spacing: Theme.gap) {
            HStack {
                Text("Сімейне коло").font(Theme.font(30, relativeTo: .title, bold: true))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                PoruchAction(title: "Закрити") { familySettingsPresented = false }
            }
            if !model.configured {
                #if os(macOS)
                PoruchAction(title: "Вибрати файл підключення", kind: .primary) { settingsImporting = true }
                #else
                Text("Щоб додати помічників, спершу підключіть цей iPhone до близької людини. Відкрийте меню і виберіть «Налаштування».")
                #endif
            } else {
                ForEach(model.snapshot?.families ?? []) { family in
                    VStack(alignment: .leading, spacing: 12) {
                        if family.pendingConfirmation {
                            Text("Чекаємо, поки близька людина підтвердить вас на своєму iPhone")
                        } else if model.role == .recipient {
                            ForEach(family.helpers) { helper in
                                Text(helper.name + (helper.confirmed ? "" : " · чекає вашого підтвердження"))
                                    .font(Theme.font(18, bold: true))
                                if !helper.confirmed {
                                    PoruchAction(title: "Підтвердити", kind: .primary) {
                                        Task { await model.membership(family.id, helper: helper.id, action: "confirm") }
                                    }
                                }
                                PoruchAction(title: "Видалити з помічників", kind: .end) {
                                    revokeTarget = Revocation(familyId: family.id, helperId: helper.id, name: helper.name, isOwn: false)
                                }
                            }
                            PoruchAction(title: "Запросити помічника", symbol: "person.badge.plus") {
                                Task { await model.createInvite(family.id) }
                            }
                        } else if let name = family.recipient?.name, let id = model.snapshot?.device.id {
                            Text(name).font(Theme.font(18, bold: true))
                            PoruchAction(title: "Вийти з цього кола", kind: .end) {
                                revokeTarget = Revocation(familyId: family.id, helperId: id, name: "", isOwn: true)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Theme.gap)
                    .background(Theme.beige, in: RoundedRectangle(cornerRadius: Theme.radius))
                }
                Text("Маєте запрошення?").font(Theme.font(18, bold: true))
                TextField("Вставте посилання із запрошення", text: $inviteText)
                    .textFieldStyle(.roundedBorder).autocorrectionDisabled()
                PoruchAction(title: "Продовжити") { Task { await model.previewInvite(inviteText) } }
                    .disabled(inviteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let preview = model.preview {
                    TrustCard(preview: preview) { Task { await model.claimInvite() } }
                }
                if let invite = model.invite { InviteCodeView(token: invite.token) }
                if model.role == .recipient {
                    Text("Номер близької людини для звичайного дзвінка").font(Theme.font(18, bold: true))
                    TextField("Наприклад, +380 67 123 45 67", text: $model.fallbackNumber)
                        .textFieldStyle(.roundedBorder)
                        #if os(iOS)
                        .keyboardType(.phonePad)
                        #endif
                    if model.fallbackNumberIsInvalid { Text("Перевірте номер телефону").foregroundStyle(Theme.action) }
                }
                PoruchAction(title: deviceLogoutTitle, kind: .end) { confirmLogout = true }
            }
        }
        .disabled(model.busy)
        .confirmationDialog(revokeTarget?.isOwn == true ? "Вийти з кола?" : "Видалити помічника?", isPresented: Binding(get: { revokeTarget != nil }, set: { if !$0 { revokeTarget = nil } }), titleVisibility: .visible, presenting: revokeTarget) { target in
            Button(target.isOwn ? "Вийти" : "Видалити", role: .destructive) {
                revokeTarget = nil
                Task { await model.membership(target.familyId, helper: target.helperId, action: "revoke") }
            }
            Button("Скасувати", role: .cancel) { revokeTarget = nil }
        } message: { target in
            Text(target.isOwn ? "Ви більше не отримуватимете прохань про допомогу. Щоб повернутися, знадобиться нове запрошення." : "\(target.name) більше не отримуватиме ваших прохань про допомогу. Щоб повернути, надішліть нове запрошення.")
        }
        .confirmationDialog("\(deviceLogoutTitle)?", isPresented: $confirmLogout, titleVisibility: .visible) {
            Button(deviceLogoutTitle, role: .destructive) { Task { await model.logout() } }
            Button("Скасувати", role: .cancel) { }
        } message: {
            #if os(macOS)
            Text("Цей Mac більше не отримуватиме прохань про допомогу. Щоб повернутися, знадобиться нове підключення.")
            #else
            Text("Ви не зможете попросити допомогу з цього iPhone, доки близька людина не підключить його знову.")
            #endif
        }
        #if os(macOS)
        .fileImporter(isPresented: $settingsImporting, allowedContentTypes: [.json]) { handleImport($0) }
        #endif
    }

    private var deviceLogoutTitle: String {
        #if os(macOS)
        "Відключити цей Mac"
        #else
        "Відключити цей iPhone"
        #endif
    }

    private func handleImport(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url): Task { await model.importFile(url) }
        case .failure: model.reportImportFailure()
        }
    }

    #if os(macOS)
    private var helperWorkspace: some View {
        HStack(spacing: 0) {
            HelperSidebar(model: model, setup: { setupPresented = true },
                          connect: { connectPhonePresented = true },
                          manage: { familySettingsPresented = true })
            Divider()
            VStack(spacing: 0) {
                HStack {
                    Text(model.activeSessionId == nil ? "Прохання про допомогу" : "Розмова")
                        .font(Theme.font(28, relativeTo: .title, bold: true))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    options
                }
                .padding(.horizontal, Theme.inset)
                .padding(.vertical, 12)
                if model.activeSessionId != nil {
                    FamilyMediaView(model: model, media: model.media)
                } else {
                    HelperScroll {
                        VStack(spacing: Theme.gap) {
                            HelperViewerPlaceholder(joined: false, waitingForScreen: false,
                                                    name: model.snapshot?.families.first?.recipient?.name)
                            ForEach(model.snapshot?.families ?? []) { family in
                                if !family.pendingConfirmation, family.ownerId == nil {
                                    PoruchAction(title: "Створити запрошення", symbol: "person.badge.plus", kind: .primary) {
                                        familySettingsPresented = true
                                        Task { await model.createInvite(family.id) }
                                    }
                                }
                                if let session = family.sessions.first(where: { $0.helperId == model.snapshot?.device.id }) {
                                    HStack {
                                        PoruchAction(title: "Перейти до розмови", kind: .primary) { Task { await model.begin(session.id) } }
                                        PoruchAction(title: "Завершити", kind: .end) { Task { await model.endSession(session.id) } }
                                    }
                                }
                            }
                            if let error = model.error { Text(error).foregroundStyle(Theme.action) }
                        }
                        .padding(.horizontal, Theme.inset)
                        .padding(.bottom, Theme.inset)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }
    #endif
}

private struct Revocation {
    let familyId: String
    let helperId: String
    let name: String
    let isOwn: Bool
}

struct QRCodeView:View {
    let text:String
    var level = "M"
    var body:some View {
        let filter=CIFilter.qrCodeGenerator()
        let _ = filter.setValue(Data(text.utf8),forKey:"inputMessage")
        let _ = filter.setValue(level,forKey:"inputCorrectionLevel")
        if let image=filter.outputImage,let cg=CIContext().createCGImage(image.transformed(by:CGAffineTransform(scaleX:8,y:8)),from:image.extent.applying(CGAffineTransform(scaleX:8,y:8))) {
            Image(decorative:cg,scale:1).resizable().interpolation(.none).scaledToFit().padding(12).background(.white)
        }
    }
}

private struct FamilyMediaView:View {
    @ObservedObject var model:FamilyModel
    @ObservedObject var media:StandModel
    var body:some View {
        VStack {
            ConversationView(media: media, name: model.conversationName,
                             fallback: model.canCallFallback
                                ? { Task { await model.callFallback() } }
                                : nil)
        }.onChange(of:media.ended) { _,ended in if ended { Task { await model.finishMedia() } } }
    }
}
