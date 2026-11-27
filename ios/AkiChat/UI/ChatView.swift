import SwiftUI
import UIKit

struct ChatView: View {
    @EnvironmentObject var store: AppStore
    @State private var sheet: ChatSheet?
    @State private var editedText = ""
    @State private var showDrawer = false
    private enum ChatSheet: Identifiable {
        case settings, providers, models, photos, advanced, thinking, search, characters, edit(Message)
        var id: String {
            switch self {
            case .settings: return "settings"
            case .providers: return "providers"
            case .models: return "models"
            case .photos: return "photos"
            case .advanced: return "advanced"
            case .thinking: return "thinking"
            case .search: return "search"
            case .characters: return "characters"
            case .edit(let message): return message.id.uuidString
            }
        }
    }
    var body: some View {
        ZStack(alignment: .leading) {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.3)
            messageList
            ChatComposer(draft: store.composer, onPhotos: { openPanel(.photos) }, onAdvanced: { openPanel(.advanced) }, onThinking: { openPanel(.thinking) }, onSearch: { openPanel(.search) })
        }
        if showDrawer {
            Color.black.opacity(0.3).edgesIgnoringSafeArea(.all).onTapGesture { withAnimation(.easeOut(duration: 0.2)) { showDrawer = false } }
            ConversationsView(onSelect: { withAnimation(.easeOut(duration: 0.2)) { showDrawer = false } }, onSettings: { showDrawer = false; sheet = .settings }, onCharacters: { showDrawer = false; sheet = .characters }).environmentObject(store)
                .frame(width: min(350, UIScreen.main.bounds.width * 0.86)).background(Theme.background).transition(.move(edge: .leading))
        }
        }
        .background(Theme.background.edgesIgnoringSafeArea(.all))
        .sheet(item: $sheet) { destination in
            sheetContent(destination).applyAppAppearance(store.settings.appearance)
        }
        .alert(isPresented: Binding(get: { store.notice != nil && sheet == nil }, set: { if !$0 { store.notice = nil } })) {
            Alert(title: Text("AkiChat"), message: Text(store.notice ?? ""), dismissButton: .default(Text("好")))
        }
    }
    @ViewBuilder
    private func sheetContent(_ destination: ChatSheet) -> some View {
        switch destination {
        case .settings: SettingsView().environmentObject(store)
        case .providers:
            NavigationView {
                ProvidersView(onConfigured: { sheet = nil }).environmentObject(store)
                    .navigationBarItems(trailing: Button("完成") { sheet = nil })
            }.navigationViewStyle(StackNavigationViewStyle())
        case .models: modelPicker
        case .advanced: AdvancedConversationView().environmentObject(store)
        case .thinking: ThinkingPanel().environmentObject(store)
        case .search: SearchPanel().environmentObject(store)
        case .characters: CharactersView(onStarted: { sheet = nil }).environmentObject(store)
        case .photos:
            PhotoPicker(completion: { result in
                switch result {
                case .success(let image): store.addImage(image)
                case .failure(let error): store.notice = error.localizedDescription
                }
            }, dimension: store.settings.options.imageDimension, quality: store.settings.options.imageQuality,
               selectionLimit: max(1, 4 - store.draftImages.count))
        case .edit(let message): editSheet(message)
        }
    }
    private func openPanel(_ destination: ChatSheet) {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        sheet = destination
    }
    private func editSheet(_ message: Message) -> some View {
        NavigationView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("发送后将替换该消息及其后续回答。图片会保留。").font(.footnote).foregroundColor(.secondary)
                    TextEditor(text: $editedText).padding(8).background(Theme.card).cornerRadius(12)
                    Button("编辑并重新发送") {
                        store.editAndResend(message.id, text: editedText); sheet = nil
                    }.disabled(editedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && message.images.isEmpty)
                }.padding().navigationTitle("编辑消息")
                .navigationBarItems(trailing: Button("取消") { sheet = nil })
            }.navigationViewStyle(StackNavigationViewStyle())
    }
    private var header: some View {
        HStack(spacing: 12) {
            IconButton(symbol: "line.horizontal.3", label: "会话抽屉") {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                withAnimation(.easeOut(duration: 0.22)) { showDrawer = true }
            }
            Button {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                sheet = .models
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(store.current?.character?.snapshot.fields.name ?? store.providerName).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                    HStack(spacing: 4) {
                        Circle().fill(store.isGenerating ? Color.orange : Theme.accent).frame(width: 5, height: 5)
                        Text((store.current?.character == nil ? "" : store.providerName + " · ") + store.selectedModelLabel).font(.caption2).foregroundColor(.secondary).lineLimit(1)
                        Image(systemName: "chevron.down").font(.system(size: 9)).foregroundColor(.secondary)
                    }
                }.foregroundColor(.primary)
            }.accessibilityIdentifier("model-selector")
            Spacer(minLength: 0)
            IconButton(symbol: "square.and.pencil", label: "新建对话") { store.newConversation() }
        }.padding(.horizontal, 18).padding(.vertical, 12).background(Theme.background)
    }
    private var messageList: some View {
        ChatTimelineView(presentation: store.chat, fontSize: store.settings.fontSize,
                         onRetry: { store.regenerate(from: $0) },
                         onEdit: { editedText = $0.content; sheet = .edit($0) },
                         welcome: AnyView(welcome), character: store.current?.character.map { CharacterIdentity($0.snapshot) },
                         greetingID: store.current?.character?.greetingMessageID,
                         thinkingExpected: ThinkingPolicy.active(store.provider, store.current))
    }
    private var welcome: some View {
        VStack(alignment: .leading, spacing: 20) {
            Spacer().frame(height: 55)
            Image(systemName: "sparkles").font(.system(size: 36)).foregroundColor(Theme.accent)
            Text("让想法，\n慢慢展开。").font(.system(.largeTitle, design: .rounded)).bold()
            Text("写作、探索、理解。\n从一个问题开始，留下有价值的对话。")
                .foregroundColor(.secondary).font(.system(size: 16)).lineSpacing(6)
            Button { sheet = .providers } label: {
                Label("配置你的 API", systemImage: "slider.horizontal.3").padding(14)
                    .background(Theme.card).cornerRadius(14)
            }.accessibilityIdentifier("configure-api")
            Text("密钥保存在设备 Keychain，聊天记录保存在本机。").font(.caption).foregroundColor(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private var modelPicker: some View {
        ModelSelectionPanel(dismiss: { sheet = nil }).environmentObject(store)
    }

}
