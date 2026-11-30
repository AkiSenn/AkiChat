import SwiftUI
import UIKit

enum Theme {
    /// Gemini adaptive accent: Google Blue in Light mode, luminous Sky Blue in Dark mode for AA+ contrast.
    static let accent = Color(UIColor {
        $0.userInterfaceStyle == .dark
            ? UIColor(red: 0.54, green: 0.71, blue: 0.97, alpha: 1)   // #8AB4F8
            : UIColor(red: 0.10, green: 0.45, blue: 0.91, alpha: 1)   // #1A73E8
    })
    /// Signature Gemini spectrum gradient (blue -> indigo -> violet -> warm coral-rose).
    static let geminiGradient = LinearGradient(
        gradient: Gradient(colors: [
            Color(red: 0.26, green: 0.52, blue: 0.96), // #4285F4
            Color(red: 0.54, green: 0.44, blue: 0.92), // #8A70EB
            Color(red: 0.61, green: 0.45, blue: 0.80), // #9B72CB
            Color(red: 0.85, green: 0.40, blue: 0.44)  // #D96570
        ]),
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    /// Soft subtle blue-violet gradient for active composer rings and accents.
    static let geminiBorderGradient = LinearGradient(
        gradient: Gradient(colors: [
            Color(red: 0.26, green: 0.52, blue: 0.96).opacity(0.65),
            Color(red: 0.61, green: 0.45, blue: 0.80).opacity(0.65),
            Color(red: 0.85, green: 0.40, blue: 0.44).opacity(0.55)
        ]),
        startPoint: .leading,
        endPoint: .trailing
    )
    /// Gemini canvas: pure crisp white in Light, warm obsidian #131314 in Dark.
    static let background = Color(UIColor {
        $0.userInterfaceStyle == .dark
            ? UIColor(red: 0.075, green: 0.075, blue: 0.078, alpha: 1) // #131314
            : .white
    })
    /// Gemini sidebar surface: #F0F4F9 in Light, #1E1F20 in Dark.
    static let drawerBackground = Color(UIColor {
        $0.userInterfaceStyle == .dark
            ? UIColor(red: 0.118, green: 0.122, blue: 0.125, alpha: 1) // #1E1F20
            : UIColor(red: 0.941, green: 0.957, blue: 0.976, alpha: 1) // #F0F4F9
    })
    /// Gemini tonal container surface: #F0F4F9 in Light, #1E1F20 in Dark.
    static let card = Color(UIColor {
        $0.userInterfaceStyle == .dark
            ? UIColor(red: 0.118, green: 0.122, blue: 0.125, alpha: 1) // #1E1F20
            : UIColor(red: 0.941, green: 0.957, blue: 0.976, alpha: 1) // #F0F4F9
    })
    /// Elevated inner surface (chips, active pills, composer inner controls).
    static let elevated = Color(UIColor {
        $0.userInterfaceStyle == .dark
            ? UIColor(red: 0.157, green: 0.165, blue: 0.173, alpha: 1) // #282A2C
            : UIColor(red: 0.914, green: 0.933, blue: 0.965, alpha: 1) // #E9EEF6
    })
    /// Gemini selected pill highlight (sidebar active chat, active feature pill).
    static let selectedPill = Color(UIColor {
        $0.userInterfaceStyle == .dark
            ? UIColor(red: 0.00, green: 0.29, blue: 0.47, alpha: 0.72) // #004A77
            : UIColor(red: 0.827, green: 0.890, blue: 0.992, alpha: 1) // #D3E3FD
    })
    /// User message bubble: soft Gemini blue-slate tint #E8EFFB in Light, #282A2C in Dark.
    static let userBubble = Color(UIColor {
        $0.userInterfaceStyle == .dark
            ? UIColor(red: 0.157, green: 0.165, blue: 0.173, alpha: 1) // #282A2C
            : UIColor(red: 0.910, green: 0.937, blue: 0.984, alpha: 1) // #E8EFFB
    })
    /// Code block body: distinct from card and userBubble in both modes.
    static let codeBackground = Color(UIColor {
        $0.userInterfaceStyle == .dark
            ? UIColor(red: 0.094, green: 0.098, blue: 0.106, alpha: 1) // #18191B
            : UIColor(red: 0.965, green: 0.973, blue: 0.984, alpha: 1) // #F6F8FB
    })
    static let codeHeader = Color(UIColor {
        $0.userInterfaceStyle == .dark
            ? UIColor(red: 0.137, green: 0.145, blue: 0.157, alpha: 1) // #232528
            : UIColor(red: 0.902, green: 0.922, blue: 0.953, alpha: 1) // #E6EBF3
    })
    static let inputFill = Color(UIColor {
        $0.userInterfaceStyle == .dark
            ? UIColor(red: 0.157, green: 0.165, blue: 0.173, alpha: 1)
            : .white
    })
    static let hairline = Color.primary.opacity(0.08)
    static func colorScheme(_ mode: AppearanceMode) -> ColorScheme? {
        switch mode {
        case .automatic: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
    static func interfaceStyle(_ mode: AppearanceMode) -> UIUserInterfaceStyle {
        switch mode {
        case .automatic: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }
    /// iOS 14 SwiftUI sheets do not reliably inherit root .preferredColorScheme;
    /// mirroring the preference onto active UIWindows keeps sheets and UIKit pickers in sync.
    static func applyWindowAppearance(_ mode: AppearanceMode) {
        let style = interfaceStyle(mode)
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows where window.overrideUserInterfaceStyle != style {
                window.overrideUserInterfaceStyle = style
            }
        }
    }
}
extension View {
    func applyAppAppearance(_ mode: AppearanceMode) -> some View {
        preferredColorScheme(Theme.colorScheme(mode))
    }
}
/// iOS 14 MenuPickerStyle omits its title inside VStack/ScrollView; pair an explicit label.
struct LabeledMenuRow<Content: View>: View {
    let title: String
    let content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title; self.content = content()
    }
    var body: some View {
        HStack(spacing: 12) {
            Text(title).font(.subheadline).foregroundColor(.primary)
            Spacer(minLength: 8)
            content.pickerStyle(MenuPickerStyle())
        }.frame(minHeight: 40)
    }
}
struct BlurView: UIViewRepresentable {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    final class Coordinator { var reduced: Bool? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> UIVisualEffectView { UIVisualEffectView() }
    func updateUIView(_ view: UIVisualEffectView, context: Context) {
        guard context.coordinator.reduced != reduceTransparency else { return }
        context.coordinator.reduced = reduceTransparency
        view.effect = reduceTransparency ? nil : UIBlurEffect(style: .systemMaterial)
        view.backgroundColor = reduceTransparency ? .secondarySystemBackground : .clear
    }
}
/// Geometric 4-point Gemini star shape (pure SwiftUI Path, zero external assets, iOS 14 safe).
struct GeminiSparkleShape: Shape {
    func path(in rect: CGRect) -> Path {
        let cx = rect.midX, cy = rect.midY
        let rx = rect.width * 0.5, ry = rect.height * 0.5
        let pinch: CGFloat = 0.22
        var path = Path()
        path.move(to: CGPoint(x: cx, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: cy), control: CGPoint(x: cx + rx * pinch, y: cy - ry * pinch))
        path.addQuadCurve(to: CGPoint(x: cx, y: rect.maxY), control: CGPoint(x: cx + rx * pinch, y: cy + ry * pinch))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: cy), control: CGPoint(x: cx - rx * pinch, y: cy + ry * pinch))
        path.addQuadCurve(to: CGPoint(x: cx, y: rect.minY), control: CGPoint(x: cx - rx * pinch, y: cy - ry * pinch))
        path.closeSubpath()
        return path
    }
}

struct GeminiSparkleView: View {
    var size: CGFloat = 24
    var animated: Bool = false
    @State private var pulse = false
    var body: some View {
        GeminiSparkleShape()
            .fill(Theme.geminiGradient)
            .frame(width: size, height: size)
            .scaleEffect(animated && pulse ? 1.12 : 1.0)
            .rotationEffect(.degrees(animated && pulse ? 18 : 0))
            .onAppear {
                guard animated else { return }
                withAnimation(Animation.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { pulse = true }
            }
            .onChange(of: animated) { active in
                if active {
                    withAnimation(Animation.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { pulse = true }
                } else {
                    withAnimation(.easeOut(duration: 0.2)) { pulse = false }
                }
            }
    }
}

struct Card<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) { content }
            .padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card).cornerRadius(22)
    }
}
struct IconButton: View {
    var symbol: String
    var label: String
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 18, weight: .medium))
                .foregroundColor(.primary.opacity(0.85))
                .frame(width: 40, height: 40)
                .background(Theme.card.opacity(0.85)).clipShape(Circle())
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }
}

struct RoundedInputModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(Theme.inputFill)
            .cornerRadius(10)
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.hairline, lineWidth: 0.5))
    }
}
extension View {
    func roundedInputStyle() -> some View { modifier(RoundedInputModifier()) }
}

struct NoticeBanner: View {
    @EnvironmentObject var store: AppStore
    var body: some View {
        if let notice = store.notice {
            HStack(alignment: .top, spacing: 10) {
                Text(notice).font(.footnote).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button { store.notice = nil } label: { Image(systemName: "xmark.circle.fill") }.accessibilityLabel("关闭提示")
            }.padding(14).background(Theme.accent.opacity(0.1)).cornerRadius(14)
        }
    }
}
