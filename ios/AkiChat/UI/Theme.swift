import SwiftUI
import UIKit

enum Theme {
    /// Adaptive accent: deep royal blue in Light mode, luminous sky-indigo in Dark mode for AA+ legibility.
    static let accent = Color(UIColor {
        $0.userInterfaceStyle == .dark
            ? UIColor(red: 0.37, green: 0.56, blue: 1.0, alpha: 1)
            : UIColor(red: 0.16, green: 0.36, blue: 0.90, alpha: 1)
    })
    static let background = Color(UIColor { $0.userInterfaceStyle == .dark ? .black : .systemGroupedBackground })
    static let drawerBackground = Color(UIColor {
        $0.userInterfaceStyle == .dark ? UIColor(white: 0.07, alpha: 1) : .systemGroupedBackground
    })
    static let card = Color(UIColor.secondarySystemGroupedBackground)
    static let userBubble = Color(UIColor {
        $0.userInterfaceStyle == .dark
            ? UIColor(red: 0.13, green: 0.17, blue: 0.25, alpha: 1)
            : UIColor(red: 0.89, green: 0.93, blue: 0.99, alpha: 1)
    })
    static let codeBackground = Color(UIColor {
        $0.userInterfaceStyle == .dark
            ? UIColor(red: 0.075, green: 0.085, blue: 0.105, alpha: 1)
            : UIColor(red: 0.955, green: 0.96, blue: 0.975, alpha: 1)
    })
    static let codeHeader = Color(UIColor {
        $0.userInterfaceStyle == .dark
            ? UIColor(red: 0.125, green: 0.138, blue: 0.168, alpha: 1)
            : UIColor(red: 0.915, green: 0.925, blue: 0.95, alpha: 1)
    })
    static let inputFill = Color(UIColor {
        $0.userInterfaceStyle == .dark ? UIColor(white: 0.15, alpha: 1) : UIColor(white: 0.945, alpha: 1)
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
struct Card<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) { content }
            .padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card).cornerRadius(20)
            .shadow(color: Color.black.opacity(0.025), radius: 10, y: 4)
    }
}
struct IconButton: View {
    var symbol: String
    var label: String
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 17, weight: .medium))
                .frame(width: 40, height: 40)
                .background(Theme.card).clipShape(Circle())
                .overlay(Circle().stroke(Theme.hairline, lineWidth: 0.5))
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
