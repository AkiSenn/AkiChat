import SwiftUI
import UIKit

enum Theme {
    static let accent = Color(red: 0.22, green: 0.38, blue: 0.91)
    static let background = Color(UIColor { $0.userInterfaceStyle == .dark ? .black : .systemGroupedBackground })
    static let card = Color(UIColor.secondarySystemGroupedBackground)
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
        Button(action: action) { Image(systemName: symbol).font(.system(size: 19, weight: .medium))
            .frame(width: 44, height: 44).background(Theme.card).clipShape(Circle()) }
            .accessibilityLabel(label)
    }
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
