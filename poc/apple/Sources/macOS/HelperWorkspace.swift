import SwiftUI
import PoruchCore

#if DEBUG
extension EnvironmentValues {
    @Entry var poruchOffscreenCapture = false
}
#endif

struct HelperScroll<Content: View>: View {
    #if DEBUG
    @Environment(\.poruchOffscreenCapture) private var offscreenCapture
    #endif
    @ViewBuilder var content: () -> Content

    var body: some View {
        #if DEBUG
        if offscreenCapture {
            content().frame(maxHeight: .infinity, alignment: .top)
        } else {
            ScrollView(content: content)
        }
        #else
        ScrollView(content: content)
        #endif
    }
}

struct HelperSidebar: View {
    @ObservedObject var model: FamilyModel
    @AppStorage(HelperAlertMode.storageKey) private var alertMode: HelperAlertMode = .call
    @AppStorage(HelperAlertMode.escalationKey) private var escalate = true
    var setup: () -> Void
    var connect: () -> Void
    var manage: () -> Void

    var body: some View {
        HelperScroll {
            VStack(alignment: .leading, spacing: Theme.gap) {
                HStack(spacing: 10) {
                    Image(systemName: "point.3.connected.trianglepath.dotted")
                        .foregroundStyle(Theme.terra)
                        .accessibilityHidden(true)
                    Text("Поруч").font(Theme.font(24, relativeTo: .title, bold: true))
                }
                Label(connectionStatus, systemImage: model.configured && !model.offline ? "checkmark.circle" : "circle.dashed")
                    .font(Theme.font(13, relativeTo: .callout, bold: true))
                    .foregroundStyle(model.configured && !model.offline ? Theme.tealInk : Theme.muted)
                Divider()
                Text("Сімейне коло")
                    .font(Theme.font(14, relativeTo: .headline, bold: true))
                    .accessibilityAddTraits(.isHeader)
                ForEach(model.snapshot?.families ?? []) { family in
                    if let name = family.recipient?.name {
                        HStack(spacing: 10) {
                            PoruchAvatar(name: name, size: 38)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(name).font(Theme.font(15, bold: true))
                                status(for: family)
                                    .font(Theme.font(12, relativeTo: .footnote))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(Theme.beige, in: RoundedRectangle(cornerRadius: 16))
                    } else {
                        Text("Запросіть близьку людину").foregroundStyle(Theme.muted)
                    }
                }
                if model.snapshot?.families.isEmpty == true {
                    PoruchAction(title: "Створити коло", symbol: "person.badge.plus", fillsWidth: true) {
                        Task { await model.createFamily() }
                    }
                }
                if !model.configured {
                    PoruchAction(title: "Налаштувати", fillsWidth: true, action: setup)
                }
                PoruchAction(title: "Підключити iPhone", symbol: "qrcode", fillsWidth: true, action: connect)
                if model.configured {
                    PoruchAction(title: "Керувати колом", fillsWidth: true, action: manage)
                }
                if model.offline {
                    PoruchAction(title: "Оновити", fillsWidth: true) { Task { await model.refresh() } }
                }
                Divider()
                alertSettings
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 264)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.beige.opacity(0.45))
    }

    private var connectionStatus: String {
        if model.offline { return "Немає зв’язку" }
        return model.configured ? "На зв’язку" : "Потрібне підключення"
    }

    private var alertSettings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Як повідомляти про прохання")
                .font(Theme.font(14, relativeTo: .headline, bold: true))
                .accessibilityAddTraits(.isHeader)
            ForEach(HelperAlertMode.allCases) { mode in
                Button {
                    alertMode = mode
                } label: {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: alertMode == mode ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(Theme.tealInk)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(mode.title).font(Theme.font(13, bold: true))
                            Text(mode.detail)
                                .font(Theme.font(12, relativeTo: .footnote))
                                .foregroundStyle(Theme.muted)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(8)
                    .background(alertMode == mode ? Theme.tealSurface : Theme.beige,
                                in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(alertMode == mode ? .isSelected : [])
            }
            Toggle("Якщо не відповім за 20 секунд, показати дзвінок", isOn: $escalate)
                .font(Theme.font(12, relativeTo: .footnote))
                .disabled(alertMode != .banner)
        }
    }

    @ViewBuilder
    private func status(for family: FamilyState) -> some View {
        if family.pendingConfirmation {
            Text("Чекає на підтвердження").foregroundStyle(Theme.muted)
        } else if let session = family.sessions.first {
            let isMine = session.helperId == model.snapshot?.device.id
            let name = family.helpers.first(where: { $0.id == session.helperId })?.name
            let title = isMine ? "Ви допомагаєте" : name.map { "Допомагає \($0)" } ?? "Допомагає інший помічник"
            HStack(spacing: 5) {
                Circle().fill(Theme.teal).frame(width: 6, height: 6).accessibilityHidden(true)
                if !isMine, let raw = session.createdAt,
                   let start = (try? Date(raw, strategy: .iso8601)) ??
                       (try? Date(raw, strategy: .iso8601.time(includingFractionalSeconds: true))) {
                    SwiftUI.TimelineView(.periodic(from: .now, by: 1)) { timeline in
                        let seconds = max(0, Int(timeline.date.timeIntervalSince(start)))
                        Text("\(title) · \(seconds / 60):\(String(format: "%02d", seconds % 60))")
                            .monospacedDigit()
                    }
                } else {
                    Text(title)
                }
            }
            .foregroundStyle(Theme.tealInk)
        } else if family.requests.contains(where: { $0.state == "pending" }) {
            Text("Просить допомогу").foregroundStyle(Theme.muted)
        } else {
            Text("Нових прохань немає").foregroundStyle(Theme.muted)
        }
    }
}

struct HelperViewerPlaceholder: View {
    let joined: Bool
    let waitingForScreen: Bool
    var name: String? = nil

    private var who: String { name ?? "Близька людина" }
    private var symbol: String { joined ? (waitingForScreen ? "hourglass" : "waveform") : "bell" }
    private var title: String {
        if !joined { return "Нових прохань немає" }
        return waitingForScreen ? "Чекаємо на дозвіл" : "Розмова голосом"
    }
    private var detail: String {
        if !joined { return "Коли \(name ?? "близька людина") попросить допомогу, ви одразу отримаєте дзвінок." }
        return waitingForScreen
            ? "\(who) вирішує, чи показати екран."
            : "Щоб побачити, що відбувається на телефоні, попросіть показати екран."
    }

    var body: some View {
        VStack(spacing: Theme.gap) {
            Image(systemName: symbol)
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(Theme.tealInk)
                .frame(width: 96, height: 96)
                .background(Theme.tealSurface, in: Circle())
                .accessibilityHidden(true)
            Text(title)
                .font(Theme.font(24, relativeTo: .title2, bold: true))
                .accessibilityAddTraits(.isHeader)
            Text(detail)
                .font(Theme.font(14, relativeTo: .callout))
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 315)
        }
        .padding(24)
        .frame(maxWidth: .infinity, minHeight: joined ? 268 : 420)
        .background(Theme.blue, in: RoundedRectangle(cornerRadius: Theme.radius))
        .overlay { RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.ink.opacity(0.12)) }
    }
}
