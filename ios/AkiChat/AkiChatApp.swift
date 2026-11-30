import SwiftUI

@main
struct AkiChatApp: App {
    @StateObject private var store = AppStore()
    init() {
        let appearance = UINavigationBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? .black : .systemGroupedBackground }
        UINavigationBar.appearance().standardAppearance = appearance
        UINavigationBar.appearance().compactAppearance = appearance
        UINavigationBar.appearance().scrollEdgeAppearance = appearance
        UITextView.appearance().backgroundColor = .clear
    }
    var body: some Scene {
        WindowGroup {
            ChatView().environmentObject(store).accentColor(Theme.accent)
                .applyAppAppearance(store.settings.appearance)
                .onAppear { Theme.applyWindowAppearance(store.settings.appearance) }
                .onChange(of: store.settings.appearance) { Theme.applyWindowAppearance($0) }
        }
    }
}
