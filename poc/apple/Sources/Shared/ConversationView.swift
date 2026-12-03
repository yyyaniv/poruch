import SwiftUI

struct ConversationView: View {
    @ObservedObject var media: StandModel
    var name: String
    var fallback: (() -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var screenConsentPresented = false
    @State private var openPickerAfterConsent = false
    @Namespace private var glass
    @AppStorage("poruch.largerText") private var largerText = false
    #if os(iOS)
    @State private var showingAnswer = true
    #endif

    var body: some View {
        #if os(iOS)
        recipientConversation
            .task {
                do {
                    try await Task.sleep(for: .milliseconds(1500))
                    showingAnswer = false
                } catch { }
            }
            .onChange(of: media.shareRequested && !showingAnswer, initial: true) { _, requested in
                if requested && !media.selectingScreen && !media.sharing { screenConsentPresented = true }
            }
            .sheet(isPresented: $screenConsentPresented, onDismiss: {
                if openPickerAfterConsent {
                    openPickerAfterConsent = false
                    media.showScreen()
                }
            }) {
                ConsentCard(symbol: "rectangle.on.rectangle",
                            title: media.shareRequested ? "\(name) просить показати екран" : "Показати екран?",
                            detail: "Помічник бачитиме ваш екран, але не зможе натискати. Ви можете зупинити показ будь-коли.",
                            note: "Перед показом закрийте приватні повідомлення.",
                            confirm: "Показати мій екран",
                            canConfirm: media.mediaConnected,
                            onConfirm: {
                                openPickerAfterConsent = true
                                screenConsentPresented = false
                            },
                            onCancel: {
                                media.declineScreenSharing()
                                screenConsentPresented = false
                            })
                    .interactiveDismissDisabled()
                    .onChange(of: media.ended) { _, ended in
                        if ended {
                            openPickerAfterConsent = false
                            screenConsentPresented = false
                        }
                    }
            }
            .onChange(of: media.videoMode) { _, mode in
                if StandModel.recipientCameraEnabled && mode == .camera {
                    SpeechPrompts.shared.say("Камера активна. Зупиніть її кнопкою за потреби.", key: "camera-\(media.timeline.entries.count)")
                }
                if mode == .screen { SpeechPrompts.shared.say("Показ екрана активний. Ви можете його зупинити.", key: "screen-\(media.timeline.entries.count)") }
            }
        #else
        helperConversation
        #endif
    }

    private var duration: some View {
        HStack(spacing: 7) {
            if let beganAt = media.conversationBeganAt {
                Image(systemName: "clock").accessibilityHidden(true)
                Text(beganAt, style: .timer)
                    .monospacedDigit()
                    .fixedSize()
                    .accessibilityLabel(Text("Тривалість розмови: \(Text(beganAt, style: .timer))"))
            } else {
                Text("З’єднуємо…")
            }
        }
        .font(Theme.font(14, relativeTo: .callout, bold: true))
        .foregroundStyle(Theme.tealInk)
        .padding(.horizontal, 13)
        .padding(.vertical, 7)
        .background(Theme.tealSurface, in: Capsule())
    }

    private var microphone: some View {
        PoruchAction(title: media.muted ? "Увімкнути мікрофон" : "Вимкнути мікрофон",
                     symbol: media.muted ? "mic.slash" : "mic", fillsWidth: true) { media.toggleMute() }
            .disabled(!media.conversationStarted)
            .accessibilityValue(media.muted ? "Мікрофон вимкнено" : "Мікрофон увімкнено")
    }

    private var problem: some View {
        Group {
            if let error = media.error {
                VStack(spacing: 8) {
                    Text(error).foregroundStyle(Theme.ink)
                    if !media.conversationStarted {
                        PoruchAction(title: "Спробувати ще раз") { media.readyOrStart() }
                        PoruchAction(title: "Дозволити мікрофон") { SetupReadiness.openSettings() }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity)
                .background(Theme.blue, in: RoundedRectangle(cornerRadius: 16))
            }
        }
    }

    #if os(iOS)
    private var recipientConversation: some View {
        GeometryReader { geometry in
            // Keep the sharing banner visible; on compact heights the controls scroll with the conversation.
            VStack(spacing: 0) {
                if media.videoMode == .screen { sharingBanner }
                ScrollView {
                    VStack(spacing: Theme.gap) {
                        Spacer(minLength: 24)
                        PoruchAvatar(name: name, size: 106)
                        Text(showingAnswer ? "\(name) відповідає" : media.mediaConnected ? "\(name) на зв’язку" : "З’єднуємо…")
                            .font(Theme.font(largerText ? 44 : 39, relativeTo: .largeTitle, bold: true))
                            .accessibilityAddTraits(.isHeader)
                        if showingAnswer {
                            Text("За мить почуєте голос")
                                .foregroundStyle(Theme.muted)
                        } else if media.mediaConnected {
                            duration
                            Text(connectionCaption)
                                .foregroundStyle(Theme.muted)
                        }
                        problem
                        if !showingAnswer { recipientVideoExtras }
                        Spacer(minLength: 24)
                        if showingAnswer {
                            endHelp
                        } else {
                            recipientControls
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 12)
                    .frame(minHeight: max(0, geometry.size.height - (media.videoMode == .screen ? 136 : 0)))
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)
                }
            }
        }
        .animation(reduceMotion ? nil : Theme.transition, value: media.videoMode)
    }

    private var connectionCaption: String {
        if StandModel.recipientCameraEnabled && media.videoMode == .camera { return "\(name) бачить зображення з камери" }
        if media.muted { return "Мікрофон вимкнено — \(name) вас не чує" }
        return "\(name) вас чує"
    }

    private var sharingBanner: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { sharingLabel; Spacer(); stopSharing }
            VStack(alignment: .leading, spacing: 10) { sharingLabel; stopSharing }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.tealSurface, in: RoundedRectangle(cornerRadius: 20))
        .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(Theme.teal.opacity(0.35)) }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private var sharingLabel: some View {
        Label(media.remoteScreenVisible ? "\(name) бачить ваш екран" : "Ви показуєте екран",
              systemImage: "rectangle.on.rectangle")
            .font(Theme.font(15, relativeTo: .callout, bold: true))
            .foregroundStyle(Theme.tealInk)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var stopSharing: some View {
        PoruchAction(title: "Зупинити показ", kind: .end) { media.stopScreen() }
    }

    private var endHelp: some View {
        PoruchAction(title: "Завершити допомогу", symbol: "phone.down", kind: .end, fillsWidth: true) { media.end() }
    }

    private var recipientControls: some View {
        GlassEffectContainer(spacing: 8) {
            VStack(spacing: 8) {
                microphone
                if media.videoMode == .none && !media.selectingScreen && !media.cameraStarting && !media.cameraRequested {
                    PoruchAction(title: "Показати мій екран", symbol: "rectangle.on.rectangle", fillsWidth: true) {
                        screenConsentPresented = true
                    }
                    .disabled(!media.mediaConnected)
                    .glassEffectID("share", in: glass)
                }
                endHelp
                if let fallback {
                    PoruchAction(title: "Звичайний дзвінок", symbol: "phone", fillsWidth: true, action: fallback)
                }
            }
            .padding(12)
            .modifier(GlassSurface(shape: RoundedRectangle(cornerRadius: Theme.radius)))
        }
        .frame(maxWidth: 500)
    }

    @ViewBuilder private var recipientVideoExtras: some View {
        if StandModel.recipientCameraEnabled && media.cameraStarting {
            ProgressView("Готуємо камеру…")
            PoruchAction(title: "Скасувати запуск камери", kind: .end) { media.stopVideo() }
        } else if StandModel.recipientCameraEnabled && media.videoMode == .camera {
            CameraPreview(session: media.camera.previewSession)
                .frame(height: 240)
                .clipShape(RoundedRectangle(cornerRadius: Theme.radius))
                .accessibilityLabel("Активний перегляд камери")
            PoruchAction(title: "Зупинити камеру", kind: .end) { media.stopVideo() }
        } else if media.selectingScreen {
            Text("Натисніть «Почати трансляцію» внизу екрана")
            PoruchAction(title: "Скасувати показ", kind: .end) { media.stopScreen() }
        } else if StandModel.recipientCameraEnabled && media.cameraRequested && media.videoMode == .none {
            VStack(spacing: 10) {
                Text("\(name) просить показати камеру")
                    .font(Theme.font(18, relativeTo: .headline, bold: true))
                PoruchAction(title: "Дозволити показ камери", kind: .primary, fillsWidth: true) { media.startCamera() }
                    .disabled(!media.mediaConnected)
                PoruchAction(title: "Не показувати камеру", fillsWidth: true) { media.declineCamera() }
            }
            .padding(Theme.gap)
            .background(Theme.blue, in: RoundedRectangle(cornerRadius: Theme.radius))
        }
        if let annotation = media.receivedAnnotation {
            AnnotationView(packet: annotation, editable: false, onSend: nil) { media.clearAnnotation() }
        }
    }
    #else
    private var helperConversation: some View {
        VStack(spacing: 0) {
            HelperScroll {
                VStack(alignment: .leading, spacing: Theme.gap) {
                    HStack(spacing: 12) {
                        PoruchAvatar(name: name, size: 46)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name).font(Theme.font(23, relativeTo: .title2, bold: true))
                                .accessibilityAddTraits(.isHeader)
                            Text(media.mediaConnected ? "На зв’язку" : "З’єднуємо…")
                                .foregroundStyle(Theme.tealInk)
                                .font(Theme.font(13, relativeTo: .callout))
                        }
                        Spacer()
                        duration
                    }
                    problem
                    if media.sharing, let track = media.remoteVideo {
                        VStack(alignment: .leading, spacing: 12) {
                            ScreenViewer(track: track)
                            if media.screenStale {
                                Label("Зображення не оновлюється", systemImage: "exclamationmark.triangle")
                                    .foregroundStyle(Theme.ink)
                            } else if !media.firstFrameReceived {
                                Text("Завантажуємо зображення…")
                            } else {
                                PoruchAction(title: "Показати, куди натиснути", symbol: "hand.point.up.left") { media.freezeAnnotation() }
                            }
                        }
                        .padding(Theme.gap)
                        .background(Theme.blue, in: RoundedRectangle(cornerRadius: Theme.radius))
                    } else {
                        HelperViewerPlaceholder(joined: true, waitingForScreen: media.shareRequested || media.cameraRequested, name: name)
                    }
                    if let annotation = media.frozenAnnotation {
                        AnnotationView(packet: annotation, editable: true, onSend: { media.sendAnnotation(marks: $0) }) { media.clearAnnotation() }
                    }
                    // Камера на iPhone вимкнена (StandModel.recipientCameraEnabled), тож запит камери не показуємо.
                }
                .padding(.horizontal, Theme.inset)
                .padding(.bottom, 12)
            }
            GlassEffectContainer(spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { helperControls }
                    VStack(spacing: 8) { helperControls }
                }
                .padding(10)
                .modifier(GlassSurface(shape: RoundedRectangle(cornerRadius: Theme.radius)))
            }
            .padding([.horizontal, .bottom], 16)
        }
    }

    @ViewBuilder private var helperControls: some View {
        microphone
        if !media.sharing {
            PoruchAction(title: "Попросити показати екран", symbol: "rectangle.on.rectangle", kind: .primary, fillsWidth: true) {
                media.requestScreenSharing()
            }
            .disabled(!media.mediaConnected || media.shareRequested || media.cameraRequested)
            .glassEffectID("share", in: glass)
        }
        PoruchAction(title: "Завершити", symbol: "phone.down", kind: .end, fillsWidth: true) { media.end() }
    }
    #endif
}
