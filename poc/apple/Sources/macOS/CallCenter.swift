import SwiftUI
import AppKit
import Combine
import UserNotifications
import PoruchCore

enum HelperAlertMode: String, CaseIterable, Identifiable {
    static let storageKey = "poruch.alertMode"
    static let escalationKey = "poruch.alertEscalate"

    case call, banner

    var id: Self { self }
    var title: String {
        switch self {
        case .call: "Дзвінок на весь екран"
        case .banner: "Сповіщення справа вгорі"
        }
    }

    var detail: String {
        switch self {
        case .call: "Звук, затемнення, поверх усіх вікон"
        case .banner: "Тихий сигнал, не заважає роботі"
        }
    }

    static var saved: Self {
        UserDefaults.standard.string(forKey: storageKey).flatMap(Self.init(rawValue:)) ?? .call
    }

    static var escalationEnabled: Bool {
        UserDefaults.standard.object(forKey: escalationKey) as? Bool ?? true
    }
}

final class CallPanel: NSPanel {
    override var canBecomeKey: Bool { !ignoresMouseEvents }
}

@MainActor
final class CallCenter: NSObject, ObservableObject {
    static let shared = CallCenter()
    static let category = "poruch.incoming-call"
    static let answerAction = "poruch.answer"
    static let declineAction = "poruch.decline"

    @Published private(set) var current: IncomingCall?
    @Published private(set) var answering = false

    private weak var model: FamilyModel?
    private var cancellables: Set<AnyCancellable> = []
    private var ticker: Timer?
    private var panels: [CallPanel] = []
    private var statusPanel: CallPanel?
    private var statusUntil: Date?
    private var sound: NSSound?
    private var ringStart: Date?
    private var escalateAt: Date?
    fileprivate private(set) var mode: HelperAlertMode = .call
    private var attentionRequest: Int?
    private var activity: NSObjectProtocol?
    private var dismissedCallId: String?

    private static let bannerSize = NSSize(width: 340, height: 150)
    private static let statusSize = NSSize(width: 340, height: 126)

    func attach(_ model: FamilyModel) {
        guard self.model == nil else { return }
        self.model = model
        // WSS і резервне опитування мають працювати у фоні.
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep], reason: "Отримання прохань про допомогу")
        model.$snapshot.sink { [weak self] _ in Task { @MainActor in self?.evaluate() } }.store(in: &cancellables)
        model.$activeSessionId.sink { [weak self] _ in Task { @MainActor in self?.evaluate() } }.store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in
                Task { @MainActor in self?.showPanels() }
            }
            .store(in: &cancellables)
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.evaluate() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
        Task { await self.prepareNotifications() }
    }

    func prepareNotifications() async {
        let center = UNUserNotificationCenter.current()
        let answer = UNNotificationAction(identifier: Self.answerAction, title: "Відповісти", options: [.foreground])
        let decline = UNNotificationAction(identifier: Self.declineAction, title: "Зараз не можу", options: [])
        center.setNotificationCategories([UNNotificationCategory(
            identifier: Self.category, actions: [answer, decline], intentIdentifiers: [], options: [])])
        _ = try? await center.requestAuthorization(options: Silence.enabled ? [.alert, .badge] : [.alert, .sound, .badge])
    }

    private func postNotification(_ call: IncomingCall) {
        let content = UNMutableNotificationContent()
        content.title = "\(call.name) просить допомогу"
        content.body = "Натисніть «Відповісти», щоб почати розмову."
        content.categoryIdentifier = Self.category
        content.userInfo = ["callId": call.id]
        let request = UNNotificationRequest(identifier: "call-\(call.id)", content: content, trigger: nil)
        Task {
            guard current?.id == call.id, mode == .call else { return }
            try? await UNUserNotificationCenter.current().add(request)
            if current?.id != call.id || mode != .call { removeNotification(call.id) }
        }
    }

    private func removeNotification(_ id: String) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["call-\(id)"])
        center.removeDeliveredNotifications(withIdentifiers: ["call-\(id)"])
    }

    func handleNotification(action: String, callId: String?) {
        switch action {
        case Self.answerAction:
            if let callId, current?.id == callId { answer() } else { showMainWindow() }
        case Self.declineAction:
            if let callId, current?.id == callId { decline() }
        default:
            showMainWindow()
        }
    }

    private func evaluate() {
        guard let model else { return }
        let now = Date()
        var next = model.activeSessionId == nil
            ? IncomingCall.current(in: model.snapshot, now: now, offline: false) : nil
        if next?.id == dismissedCallId { next = nil }
        if next?.id != current?.id {
            var takeover: IncomingCall.TakenOver?
            if let old = current {
                if old.id != dismissedCallId {
                    takeover = IncomingCall.takenOver(previous: old, in: model.snapshot)
                }
                finish(old)
            }
            current = next
            answering = false
            if let next { begin(next, now: now) }
            if let takeover {
                showTakenOver(takeover, now: now)
            } else if next == nil {
                positionStatus()
            }
        }
        if let statusUntil, now >= statusUntil { hideStatus() }
        if let call = current, let escalateAt, now >= escalateAt, !answering,
           HelperAlertMode.escalationEnabled {
            present(call, as: .call, now: now, playSound: true)
        }
        if let start = ringStart, !IncomingCall.isRinging(since: start, now: now) { stopSound() }
    }

    private func begin(_ call: IncomingCall, now: Date) {
        let savedMode = HelperAlertMode.saved
        present(call, as: savedMode, now: now, playSound: true)
        if savedMode == .banner, HelperAlertMode.escalationEnabled {
            escalateAt = now.addingTimeInterval(20)
        }
        NSApp.dockTile.badgeLabel = "1"
    }

    private func present(_ call: IncomingCall, as mode: HelperAlertMode, now: Date, playSound: Bool) {
        self.mode = mode
        escalateAt = nil
        stopSound()
        cancelAttention()
        showPanels()
        if playSound { startSound(looping: mode == .call, now: now) }
        if mode == .call {
            postNotification(call)
            attentionRequest = NSApp.requestUserAttention(.criticalRequest)
        } else {
            removeNotification(call.id)
        }
    }

    private func finish(_ call: IncomingCall) {
        stopSound()
        escalateAt = nil
        hidePanels()
        removeNotification(call.id)
        NSApp.dockTile.badgeLabel = nil
        cancelAttention()
    }

    private func cancelAttention() {
        if let attentionRequest { NSApp.cancelUserAttentionRequest(attentionRequest) }
        attentionRequest = nil
    }

    func answer() {
        guard let model, let call = current, !answering else { return }
        answering = true
        stopSound()
        Task {
            await model.accept(call.id)
            if current?.id == call.id { answering = false }
            if model.activeSessionId != nil { showMainWindow() }
            evaluate()
        }
    }

    func decline() {
        guard let model, let call = current, !answering else { return }
        dismissedCallId = call.id
        Task {
            await model.decline(call.id)
            evaluate()
        }
        evaluate()
    }

    func collapse() {
        guard let current, mode == .call else { return }
        present(current, as: .banner, now: Date(), playSound: false)
    }

    func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: { !($0 is NSPanel) && $0.canBecomeMain }) {
            window.makeKeyAndOrderFront(nil)
        } else {
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    private func startSound(looping: Bool, now: Date) {
        guard !Silence.enabled else { return }
        let path = "/System/Library/Sounds/Hero.aiff"
        sound = NSSound(contentsOfFile: path, byReference: true) ?? NSSound(named: "Ping")
        sound?.loops = looping
        sound?.play()
        ringStart = looping ? now : nil
    }

    private func stopSound() {
        sound?.stop()
        sound = nil
        ringStart = nil
    }

    private func showPanels() {
        hidePanels()
        defer { positionStatus() }
        guard current != nil else { return }

        if mode == .banner {
            guard let frame = cornerFrame(size: Self.bannerSize) else { return }
            let panel = makePanel(frame: frame, level: .statusBar)
            let host = NSHostingView(rootView: IncomingCallPanelView(center: self))
            host.sizingOptions = []
            panel.contentView = host
            panels = [panel]
            panel.orderFrontRegardless()
            return
        }

        let main = NSScreen.main
        for screen in NSScreen.screens {
            let panel = makePanel(frame: screen.frame, level: .screenSaver)
            let backdrop = NSVisualEffectView(frame: NSRect(origin: .zero, size: screen.frame.size))
            backdrop.material = .fullScreenUI
            backdrop.blendingMode = .behindWindow
            backdrop.state = .active
            let host = NSHostingView(rootView: IncomingCallPanelView(center: self))
            host.sizingOptions = []
            host.frame = backdrop.bounds
            host.autoresizingMask = [.width, .height]
            backdrop.addSubview(host)
            panel.contentView = backdrop
            panels.append(panel)
            panel.orderFrontRegardless()
            if screen == main { panel.makeKey() }
        }
    }

    private func hidePanels() {
        for panel in panels { panel.orderOut(nil) }
        panels.removeAll()
    }

    private func showTakenOver(_ takeover: IncomingCall.TakenOver, now: Date) {
        hideStatus()
        guard let frame = cornerFrame(size: Self.statusSize) else { return }
        let panel = makePanel(frame: frame, level: .statusBar)
        panel.ignoresMouseEvents = true
        let host = NSHostingView(rootView: TakenOverBanner(takeover: takeover))
        host.sizingOptions = []
        panel.contentView = host
        statusPanel = panel
        statusUntil = now.addingTimeInterval(5)
        positionStatus()
    }

    private func hideStatus() {
        statusPanel?.orderOut(nil)
        statusPanel = nil
        statusUntil = nil
    }

    private func positionStatus() {
        guard let statusPanel else { return }
        let offset = current != nil && mode == .banner ? Self.bannerSize.height + 12 : 0
        guard let frame = cornerFrame(size: Self.statusSize, offset: offset) else { return }
        statusPanel.level = current != nil && mode == .call ? .screenSaver : .statusBar
        statusPanel.setFrame(frame, display: true)
        statusPanel.orderFrontRegardless()
    }

    private func cornerFrame(size: NSSize, offset: CGFloat = 0) -> NSRect? {
        guard let frame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else { return nil }
        return NSRect(x: frame.maxX - size.width - 12, y: frame.maxY - size.height - 12 - offset,
                      width: size.width, height: size.height)
    }

    private func makePanel(frame: NSRect, level: NSWindow.Level) -> CallPanel {
        let panel = CallPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
        panel.level = level
        panel.appearance = NSAppearance(named: .aqua)
        panel.becomesKeyOnlyIfNeeded = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = level != .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.setFrame(frame, display: false)
        return panel
    }
}

struct IncomingCallPanelView: View {
    @ObservedObject var center: CallCenter
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private var mode: HelperAlertMode { center.mode }

    var body: some View {
        if let call = center.current {
            Group {
                switch mode {
                case .call:
                    card(call)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.black.opacity(reduceTransparency ? 1 : 0.5))
                case .banner:
                    banner(call)
                }
            }
            .foregroundStyle(Theme.ink)
            .environment(\.colorScheme, .light)
        }
    }

    private func card(_ call: IncomingCall) -> some View {
        VStack(spacing: 13) {
            PoruchAvatar(name: call.name, size: 76)
            VStack(spacing: 3) {
                Text(call.name)
                    .font(Theme.font(38, relativeTo: .largeTitle, bold: true))
                    .lineLimit(2)
                Text("просить допомогу")
                    .font(Theme.font(18))
                    .foregroundStyle(Theme.muted)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(call.name) просить допомогу")
            .accessibilityAddTraits(.isHeader)
            countdown(call, prefix: "Чекає ще")
                .font(Theme.font(14, relativeTo: .callout, bold: true))
                .foregroundStyle(Theme.tealInk)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Theme.tealSurface, in: Capsule())
            actions
            Button(action: center.collapse) {
                Text("Згорнути")
                    .underline()
                    .font(Theme.font(13, relativeTo: .callout, bold: true))
                    .foregroundStyle(Theme.tealInk)
            }
            .buttonStyle(.plain)
        }
        .multilineTextAlignment(.center)
        .padding(28)
        .frame(width: 460)
        .background(Theme.cream, in: RoundedRectangle(cornerRadius: Theme.radius))
        .shadow(color: .black.opacity(0.22), radius: 24, y: 10)
        .padding(16)
    }

    private func banner(_ call: IncomingCall) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                PoruchAvatar(name: call.name, size: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(call.name) просить допомогу")
                        .font(Theme.font(15, bold: true))
                        .lineLimit(2)
                        .accessibilityAddTraits(.isHeader)
                    countdown(call, prefix: "Чекає ще")
                        .font(Theme.font(12, relativeTo: .footnote))
                        .foregroundStyle(Theme.muted)
                }
            }
            actions
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Theme.cream, in: RoundedRectangle(cornerRadius: 20))
    }

    private func countdown(_ call: IncomingCall, prefix: String) -> some View {
        SwiftUI.TimelineView(.periodic(from: .now, by: 1)) { timeline in
            if case .remaining(let seconds) = RequestCountdown.state(expiresAt: call.expiresAt, now: timeline.date, offline: false) {
                Text("\(prefix) \(seconds / 60):\(String(format: "%02d", seconds % 60))")
                    .monospacedDigit()
                    .accessibilityLabel("Залишилось \(seconds) секунд")
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 10) {
            Button("Зараз не можу", action: center.decline)
                .buttonStyle(CallActionStyle(compact: mode == .banner, primary: false))
                .accessibilityHint("Інші помічники ще зможуть відповісти")
            Button(action: center.answer) {
                Label(center.answering ? "З’єднуємо…" : "Відповісти", systemImage: "phone")
            }
            .buttonStyle(CallActionStyle(compact: mode == .banner, primary: true))
            .keyboardShortcut(.defaultAction)
        }
        .disabled(center.answering)
    }
}

private struct CallActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    let compact: Bool
    let primary: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.font(compact ? 13 : 16, bold: true))
            .foregroundStyle(primary ? Theme.cream : Theme.ink)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: compact ? 34 : Theme.touchTarget)
            .background(primary ? Theme.teal : Theme.beige, in: Capsule())
            .opacity(!isEnabled ? 0.55 : configuration.isPressed ? 0.8 : 1)
    }
}

private struct TakenOverBanner: View {
    let takeover: IncomingCall.TakenOver

    var body: some View {
        HStack(spacing: 10) {
            PoruchAvatar(name: takeover.helperName, size: 40)
            VStack(alignment: .leading, spacing: 4) {
                Text("Вже допомагає \(takeover.helperName)")
                    .font(Theme.font(15, bold: true))
                    .foregroundStyle(Theme.tealInk)
                    .lineLimit(2)
                Text("\(takeover.helperName) уже розмовляє з \(takeover.recipientName). Вам нічого робити не треба.")
                    .font(Theme.font(13, relativeTo: .callout))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(3)
            }
        }
        .accessibilityElement(children: .combine)
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Theme.cream, in: RoundedRectangle(cornerRadius: 20))
        .environment(\.colorScheme, .light)
    }
}
