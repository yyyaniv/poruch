import SwiftUI
import PoruchCore

struct ConsentCard: View {
    var symbol: String
    var title: String
    var detail: String
    var note: String? = nil
    var confirm: String
    var canConfirm = true
    var onConfirm: () -> Void
    var onCancel: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.gap) {
                Image(systemName: symbol)
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(Theme.tealInk)
                    .frame(width: 60, height: 60)
                    .background(Theme.tealSurface, in: Circle())
                    .accessibilityHidden(true)
                Text(title)
                    .font(Theme.font(31, relativeTo: .title, bold: true))
                    .accessibilityAddTraits(.isHeader)
                Text(detail)
                if let note {
                    Text(note)
                        .foregroundStyle(Theme.muted)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.blue, in: RoundedRectangle(cornerRadius: 16))
                }
                GlassEffectContainer(spacing: 10) {
                    VStack(spacing: 10) {
                        PoruchAction(title: confirm, kind: .primary, fillsWidth: true, height: 52, action: onConfirm)
                            .disabled(!canConfirm)
                        PoruchAction(title: "Не зараз", fillsWidth: true, action: onCancel)
                    }
                }
            }
            .padding(Theme.inset)
        }
        .modifier(PoruchSurface())
        #if os(iOS)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #else
        .frame(width: 440, height: 370)
        #endif
    }
}

struct TrustCard: View {
    var preview: InvitePreview
    var confirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(preview.kind == "recipient" ? "Додати до помічників: \(preview.helperName)?" : "Приєднатися до сімейного кола?",
                  systemImage: "person.badge.shield.checkmark")
                .font(Theme.font(20, relativeTo: .headline, bold: true))
                .accessibilityAddTraits(.isHeader)
            Text(preview.kind == "recipient"
                 ? "\(preview.helperName) зможе отримувати ваші запити про допомогу."
                 : "Близька людина підтвердить вас на своєму iPhone.")
            PoruchAction(title: preview.kind == "recipient" ? "Підтвердити помічника" : "Попросити приєднання",
                         kind: .primary, fillsWidth: true, action: confirm)
        }
        .padding(Theme.gap)
        .background(Theme.blue, in: RoundedRectangle(cornerRadius: Theme.radius))
    }
}
