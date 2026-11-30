import SwiftUI

@main
struct AkiChatApp: App {
    @StateObject private var store = AppStore()
    init() {
        let appearance = UINavigationBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.075, green: 0.075, blue: 0.078, alpha: 1) : .white }
        appearance.shadowColor = .clear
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
