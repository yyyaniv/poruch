import SwiftUI
import PoruchCore

struct RecipientHome<Options: View>: View {
    @ObservedObject var model: FamilyModel
    var setup: () -> Void
    @ViewBuilder var options: () -> Options
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("poruch.largerText") private var largerText = false
    @State private var dismissedDeclineId: String?
    @Namespace private var glass

    private var family: FamilyState? {
        let families = model.snapshot?.families.filter { !$0.pendingConfirmation } ?? []
        return families.first { $0.helpers.contains(where: \.confirmed) }
            ?? families.first { $0.requests.first?.state == "declined" }
    }
    private var confirmedHelperNames: [String] { family?.helpers.filter(\.confirmed).map(\.name) ?? [] }
    private var helpersCaption: String {
        let names = confirmedHelperNames
        guard names.count > 1 else { return names.first.map { "\($0) отримає ваш запит" } ?? "" }
        return "\(names.dropLast().joined(separator: ", ")) і \(names.last!) отримають ваш запит"
    }
    private var request: HelpRequest? { family?.requests.first { $0.state == "pending" } }
    private var stage: String {
        if model.showFeedback { return "feedback" }
        if request != nil { return "waiting" }
        if family?.sessions.first != nil { return "accepted" }
        if let latest = family?.requests.first {
            if latest.state == "declined", latest.id != dismissedDeclineId { return "declined" }
            if latest.state == "expired" { return "unanswered" }
        }
        return "home"
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                GlassEffectContainer(spacing: 18) {
                    VStack(spacing: 0) {
                        header
                        Spacer(minLength: 30)
                        VStack(spacing: 24) {
                            mainContent
                            if model.offline {
                                Text("Немає зв’язку").foregroundStyle(Theme.muted)
                                PoruchAction(title: "Оновити") { Task { await model.refresh() } }
                            }
                            if let error = model.error {
                                Text(error).foregroundStyle(Theme.ink)
                                    .padding(12).background(Theme.blue, in: RoundedRectangle(cornerRadius: 16))
                            }
                        }
                        .frame(maxWidth: 440)
                        .multilineTextAlignment(.center)
                        .padding(.bottom, 14)
                        Spacer(minLength: 36)
                    }
                    .padding(.horizontal, 20)
                    .frame(minHeight: geometry.size.height)
                    .frame(maxWidth: .infinity)
                }
            }
            .defaultScrollAnchor(.center, for: .alignment)
        }
        .animation(reduceMotion ? nil : Theme.transition, value: stage)
    }

    private var header: some View {
        Text("Поруч")
            .font(Theme.font(largerText ? 20 : 17, bold: true))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 52)
            .frame(maxWidth: .infinity, minHeight: 52)
            .overlay(alignment: .topTrailing) { options() }
            .padding(.top, 5)
    }

    @ViewBuilder private var mainContent: some View {
        switch stage {
        case "feedback":
            statusSymbol("checkmark", color: Theme.tealInk, fill: Theme.tealSurface)
            title("Чи вдалося?")
            Text("Допомогу завершено")
                .foregroundStyle(Theme.muted)
            ForEach(["Так", "Частково", "Ні"], id: \.self) { answer in
                PoruchAction(title: answer, fillsWidth: true) { model.submitFeedback(answer) }
            }
            PoruchAction(title: "Пропустити") { model.submitFeedback(nil) }
        case "waiting":
            WaitingEmblem()
            title("Чекаємо відповіді…")
            if let request {
                SwiftUI.TimelineView(.periodic(from: .now, by: 1)) { context in
                    let countdown = RequestCountdown.state(expiresAt: request.expiresAt, now: context.date, offline: model.offline)
                    switch countdown {
                    case .remaining(let seconds):
                        Text("\(seconds / 60):\(String(format: "%02d", seconds % 60))")
                            .font(Theme.font(28, relativeTo: .title, bold: true))
                            .monospacedDigit()
                            .accessibilityLabel("Залишилось \(seconds) секунд")
                    case .expiredAwaitingServer: Text("Ще мить…")
                    case .offlineStale: EmptyView()
                    case .unknownExpiry: EmptyView()
                    }
                }
                if let count = request.declinedBy?.count, count > 0 {
                    Text("Не можуть зараз: \(count) із \(family?.helpers.filter(\.confirmed).count ?? 0)")
                        .foregroundStyle(Theme.muted)
                }
                PoruchAction(title: "Скасувати", symbol: "xmark", fillsWidth: true) {
                    Task { await model.cancel(request.id) }
                }
                .glassEffectID("request", in: glass)
            }
        case "accepted":
            if let family, let session = family.sessions.first {
                let name = family.helpers.first { $0.id == session.helperId }?.name ?? "Помічник"
                PoruchAvatar(name: name)
                title("\(name) готовий допомогти")
                PoruchAction(title: "Почати розмову", symbol: "phone", kind: .primary, fillsWidth: true) {
                    Task { await model.begin(session.id) }
                }
                PoruchAction(title: "Відмовитися", kind: .end, fillsWidth: true) {
                    Task { await model.endSession(session.id) }
                }
            }
        case "declined":
            statusSymbol("clock", color: Theme.ink, fill: Theme.blue)
            title("Зараз ніхто не може")
            let names = confirmedHelperNames
            Text(names.isEmpty ? "Близькі зайняті." : "\(names.joined(separator: " і ")) зайняті. Можна подзвонити звичайно.")
                .foregroundStyle(Theme.muted)
            fallbackAction(names.first.map { "Подзвонити \($0)" } ?? "Подзвонити звичайно", kind: .primary)
            PoruchAction(title: "Спробувати пізніше", fillsWidth: true) {
                dismissedDeclineId = family?.requests.first?.id
            }
        case "unanswered":
            statusSymbol("phone.down", color: Theme.ink, fill: Theme.blue)
            title("Ніхто не відповів")
            Text("Близькі можуть бути зайняті. Спробуйте ще раз трохи згодом.")
                .foregroundStyle(Theme.muted)
            requestAction("Спробувати ще раз", symbol: "arrow.clockwise")
            fallbackAction("Подзвонити звичайно")
        default:
            title("Потрібна\nдопомога?", size: 52)
            if !confirmedHelperNames.isEmpty {
                requestAction("Попросити допомогу", symbol: "hand.raised")
                Text(helpersCaption)
                    .font(Theme.font(largerText ? 21 : 18))
                    .foregroundStyle(Theme.ink)
            } else if model.configured && model.snapshot == nil && !model.offline {
                ProgressView("Підключаємося…")
            } else {
                PoruchAction(title: "Налаштувати разом", symbol: "hand.raised", kind: .primary,
                             fillsWidth: true, height: 64, action: setup)
                Text("Попросіть близьку людину підключити «Поруч»")
                    .foregroundStyle(Theme.muted)
            }
            if model.offline { fallbackAction("Подзвонити звичайно") }
        }
    }

    @ViewBuilder private func fallbackAction(_ title: String, kind: PoruchActionKind = .secondary) -> some View {
        if model.canCallFallback {
            PoruchAction(title: title, symbol: "phone", kind: kind, fillsWidth: true) {
                Task { await model.callFallback() }
            }
        }
    }

    private func title(_ value: String, size: CGFloat = 39) -> some View {
        Text(value)
            .font(Theme.font(largerText ? size * 1.12 : size, relativeTo: .largeTitle, bold: true))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    private func requestAction(_ title: String, symbol: String) -> some View {
        PoruchAction(title: title, symbol: symbol, kind: .primary, fillsWidth: true, height: 64) {
            if let family { Task { await model.request(family.id) } }
        }
        .disabled(model.offline || model.busy)
        .glassEffectID("request", in: glass)
    }

    private func statusSymbol(_ symbol: String, color: Color, fill: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 32, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: 80, height: 80)
            .background(fill, in: Circle())
            .accessibilityHidden(true)
    }
}

private struct WaitingEmblem: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        ZStack {
            Circle().strokeBorder(Theme.terra.opacity(0.36), lineWidth: 2)
                .scaleEffect(pulse ? 1.10 : 0.86)
                .opacity(pulse ? 0.55 : 1)
            Circle().fill(Theme.beige).padding(11)
            Image(systemName: "hourglass")
                .font(.system(size: 32, weight: .semibold))
                .foregroundStyle(Theme.action)
        }
        .frame(width: 96, height: 96)
        .accessibilityHidden(true)
        .onAppear {
            if !reduceMotion {
                withAnimation(.easeInOut(duration: 1.25).repeatForever(autoreverses: true)) { pulse = true }
            }
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced { withAnimation(nil) { pulse = false } }
            else { withAnimation(.easeInOut(duration: 1.25).repeatForever(autoreverses: true)) { pulse = true } }
        }
    }
}
