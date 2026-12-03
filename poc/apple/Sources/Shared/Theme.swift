import SwiftUI
#if os(macOS)
import CoreText
#endif

enum Theme {
    static let cream = Color("Cream")
    static let ink = Color("Ink")
    static let muted = Color("Muted")
    static let terra = Color("AccentColor")
    static let beige = Color("Beige")
    static let blue = Color("Blue")
    static let teal = Color("Teal")
    static let action = Color("TerraAction")
    static let onAction = Color("OnTerra")
    static let tealSurface = Color("TealSurface")
    static let tealInk = Color("TealInk")

    static let inset: CGFloat = 24
    static let radius: CGFloat = 28
    static let gap: CGFloat = 16
    static let touchTarget: CGFloat = 44
    static let transition = Animation.spring(response: 0.38, dampingFraction: 0.86)

    static func font(_ size: CGFloat, relativeTo style: Font.TextStyle = .body, bold: Bool = false) -> Font {
        .custom(bold ? "Manrope-Bold" : "Manrope-Regular", size: size, relativeTo: style)
    }

    #if os(macOS)
    static func registerFonts() {
        for weight in ["regular", "bold"] {
            if let url = Bundle.main.url(forResource: "Manrope-\(weight)", withExtension: "ttf", subdirectory: "Fonts") {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
    }
    #endif
}

struct PoruchSurface: ViewModifier {
    @AppStorage("poruch.largerText") private var largerText = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @AppStorage("poruch.highContrast") private var highContrast = false

    func body(content: Content) -> some View {
        content
            .font(Theme.font(largerText ? 20 : 16))
            .foregroundStyle(Theme.ink)
            .tint(Theme.terra)
            .preferredColorScheme(.light)
            .background {
                Theme.cream.ignoresSafeArea()
                if !(reduceTransparency || contrast == .increased || highContrast) {
                    LinearGradient(stops: [.init(color: Theme.cream, location: 0.42),
                                           .init(color: Theme.beige.opacity(0.32), location: 1)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                        .ignoresSafeArea()
                }
            }
    }
}

struct GlassSurface<S: Shape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @AppStorage("poruch.highContrast") private var highContrast = false
    var shape: S
    var interactive = false

    func body(content: Content) -> some View {
        if reduceTransparency || contrast == .increased || highContrast {
            content.background(Theme.beige, in: shape)
        } else {
            content.glassEffect(.regular.tint(Theme.beige.opacity(0.65)).interactive(interactive), in: shape)
        }
    }
}

enum PoruchActionKind {
    case primary, secondary, end

    var fill: Color {
        switch self {
        case .primary: Theme.action
        case .secondary: Theme.beige
        case .end: Theme.ink
        }
    }

    var ink: Color {
        switch self {
        case .primary: Theme.onAction
        case .secondary: Theme.ink
        case .end: Theme.cream
        }
    }
}

struct PoruchAction: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @AppStorage("poruch.highContrast") private var highContrast = false
    @AppStorage("poruch.largerText") private var largerText = false
    var title: String
    var symbol: String? = nil
    var kind: PoruchActionKind = .secondary
    var fillsWidth = false
    var height: CGFloat = Theme.touchTarget
    var action: () -> Void

    var body: some View {
        let button = Button(action: action) {
            HStack(spacing: 10) {
                if let symbol {
                    Image(systemName: symbol).foregroundStyle(kind.ink).accessibilityHidden(true)
                }
                Text(title)
                    .foregroundStyle(kind.ink)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.center)
            .font(Theme.font(largerText ? 20 : 16, bold: true))
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: height)
        }
        if reduceTransparency || contrast == .increased || highContrast || kind == .end {
            button.buttonStyle(SolidActionStyle(kind: kind))
        } else if kind == .primary {
            button.buttonStyle(.glassProminent).buttonBorderShape(.capsule).tint(Theme.action)
        } else {
            button.buttonStyle(.glass).buttonBorderShape(.capsule).tint(Theme.beige)
        }
    }
}

private struct SolidActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    var kind: PoruchActionKind

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(kind.ink)
            .background(kind.fill, in: Capsule())
            .opacity(!enabled ? 0.50 : configuration.isPressed ? 0.78 : 1)
    }
}

struct PoruchAvatar: View {
    var name: String
    var size: CGFloat = 80

    var body: some View {
        Text(name.first.map { String($0).uppercased() } ?? "?")
            .font(Theme.font(size * 0.43, relativeTo: .title, bold: true))
            .lineLimit(1)
            .minimumScaleFactor(0.55)
            .foregroundStyle(Theme.tealInk)
            .frame(width: size, height: size)
            .background(Theme.tealSurface, in: Circle())
            .overlay { Circle().strokeBorder(Theme.teal.opacity(0.24)) }
            .accessibilityHidden(true)
    }
}
