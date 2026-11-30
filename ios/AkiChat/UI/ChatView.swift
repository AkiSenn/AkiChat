import SwiftUI
import UIKit

struct ChatView: View {
    @EnvironmentObject var store: AppStore
    @State private var sheet: ChatSheet?
    @State private var editedText = ""
    @State private var showDrawer = false
    @GestureState private var drawerDrag: CGFloat = 0
    @State private var canPresentNoticeAlert = true
    private enum ChatSheet: Identifiable {
        case settings, providers, models, photos, advanced, thinking, search, characters, roleInfo(CharacterRecord), edit(Message)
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
            case .roleInfo(let card): return "role-" + card.id.uuidString
            case .edit(let message): return message.id.uuidString
            }
        }
    }
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                VStack(spacing: 0) {
                    header
                    Divider().opacity(0.3)
                    ZStack(alignment: .leading) {
                        messageList
                        if !showDrawer {
                            Color.clear.frame(width: 16).contentShape(Rectangle())
                                .simultaneousGesture(
                                    DragGesture(minimumDistance: 20).onEnded { value in
                                        if value.translation.width > 48 && abs(value.translation.width) > abs(value.translation.height) * 1.2 {
                                            openDrawer()
                                        }
                                    }
                                )
                        }
                    }
                    ChatComposer(draft: store.composer, onPhotos: { openPanel(.photos) }, onAdvanced: { openPanel(.advanced) }, onThinking: { openPanel(.thinking) }, onSearch: { openPanel(.search) })
                }
                if showDrawer {
                    Color.black.opacity(0.42).edgesIgnoringSafeArea(.all)
                        .onTapGesture { closeDrawer() }
                        .zIndex(1)
                        .transition(.opacity)
                    ZStack(alignment: .leading) {
                        ConversationsView(onSelect: { closeDrawer() },
                                          onSettings: { showDrawer = false; sheet = .settings },
                                          onCharacters: { showDrawer = false; sheet = .characters })
                            .environmentObject(store)
                            .frame(width: min(350, geo.size.width * 0.86))
                            .background(Theme.drawerBackground)
                            .overlay(Rectangle().fill(Theme.hairline).frame(width: 0.75), alignment: .trailing)
                            .shadow(color: Color.black.opacity(0.32), radius: 16, x: 4, y: 0)
                            .offset(x: min(0, drawerDrag))
                            .simultaneousGesture(
                                DragGesture(minimumDistance: 24)
                                    .updating($drawerDrag) { value, state, _ in
                                        if value.translation.width < 0 && abs(value.translation.width) > abs(value.translation.height) * 1.2 {
                                            state = value.translation.width
                                        }
                                    }
                                    .onEnded { value in
                                        if value.translation.width < -70 || value.predictedEndTranslation.width < -140 {
                                            closeDrawer()
                                        }
                                    }
                            )
                    }
                    .zIndex(2)
                    .transition(.move(edge: .leading))
                }
            }
        }
        .background(Theme.background.edgesIgnoringSafeArea(.all))
        .sheet(item: $sheet, onDismiss: {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { canPresentNoticeAlert = true }
        }) { destination in
            sheetContent(destination).applyAppAppearance(store.settings.appearance)
        }
        .onChange(of: sheet == nil) { isNil in
            if !isNil { canPresentNoticeAlert = false }
        }
        .alert(isPresented: Binding(get: { store.notice != nil && sheet == nil && !showDrawer && canPresentNoticeAlert }, set: { if !$0 { store.notice = nil } })) {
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
        case .roleInfo(let card):
            NavigationView {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        CharacterInformation(card: card)
                        Text("当前角色对话用户称呼：\(CharacterPrompt.userName(store.settings))（可在“应用设置”中修改）。").font(.caption).foregroundColor(.secondary)
                    }.padding(18)
                }.background(Theme.background.edgesIgnoringSafeArea(.all)).navigationTitle("当前角色设定").navigationBarTitleDisplayMode(.inline)
                    .navigationBarItems(trailing: Button("完成") { sheet = nil })
            }.navigationViewStyle(StackNavigationViewStyle())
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
    private func openDrawer() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        withAnimation(.easeOut(duration: 0.22)) { showDrawer = true }
    }
    private func closeDrawer() {
        withAnimation(.easeOut(duration: 0.2)) {
            showDrawer = false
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
                TextEditor(text: $editedText).roundedInputStyle()
                Button {
                    store.editAndResend(message.id, text: editedText); sheet = nil
                } label: {
                    Text("编辑并重新发送").fontWeight(.semibold).frame(maxWidth: .infinity).padding(14)
                        .foregroundColor(.white).background(Theme.accent).cornerRadius(14)
                }.disabled(editedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && message.images.isEmpty)
            }.padding().background(Theme.background.edgesIgnoringSafeArea(.all))
                .navigationTitle("编辑消息").navigationBarTitleDisplayMode(.inline)
                .navigationBarItems(trailing: Button("取消") { sheet = nil })
        }.navigationViewStyle(StackNavigationViewStyle())
    }
    private var header: some View {
        HStack(spacing: 12) {
            IconButton(symbol: "line.horizontal.3", label: "会话抽屉") {
                openDrawer()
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
            if let card = store.current?.character?.snapshot {
                IconButton(symbol: "person.text.rectangle", label: "角色设定") { openPanel(.roleInfo(card)) }
            }
            IconButton(symbol: "square.and.pencil", label: "新建对话") { store.newConversation() }
        }.padding(.horizontal, 14).padding(.vertical, 10).background(Theme.background)
    }
    private var messageList: some View {
        ChatTimelineView(presentation: store.chat, fontSize: store.settings.fontSize,
                         onRetry: { store.regenerate(from: $0) },
                         onEdit: { editedText = $0.content; sheet = .edit($0) },
                         welcome: AnyView(welcome), character: store.current?.character.map { CharacterIdentity($0.snapshot) },
                         greetingID: store.current?.character?.greetingMessageID,
                         thinkingExpected: ThinkingPolicy.active(store.provider, store.current),
                         isGenerating: store.isGenerating)
    }
    private var welcome: some View {
        VStack(alignment: .leading, spacing: 18) {
            Spacer().frame(height: 44)
            Image(systemName: "sparkles").font(.system(size: 34)).foregroundColor(Theme.accent)
            Text("让想法，\n慢慢展开。").font(.system(.largeTitle, design: .rounded)).bold()
            Text("写作、探索、理解。\n从一个问题开始，留下有价值的对话。")
                .foregroundColor(.secondary).font(.system(size: 15)).lineSpacing(5)
            if store.hasConfiguredCredential {
                VStack(alignment: .leading, spacing: 10) {
                    quickPromptChip("帮我梳理一个复杂问题的思路", icon: "list.bullet.indent")
                    quickPromptChip("润色一段中文表达，保留原意", icon: "wand.and.stars")
                    quickPromptChip("逐行解释一段代码并找出潜在问题", icon: "chevron.left.slash.chevron.right")
                }
                HStack(spacing: 12) {
                    Button { openPanel(.characters) } label: {
                        Label("角色库", systemImage: "person.crop.square")
                            .font(.subheadline).padding(.horizontal, 12).padding(.vertical, 9)
                            .background(Theme.card).cornerRadius(12)
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.hairline, lineWidth: 0.5))
                    }
                    Button { openPanel(.providers) } label: {
                        Label("管理 API", systemImage: "slider.horizontal.3")
                            .font(.subheadline).foregroundColor(.secondary)
                            .padding(.horizontal, 12).padding(.vertical, 9)
                            .background(Theme.card).cornerRadius(12)
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.hairline, lineWidth: 0.5))
                    }.accessibilityIdentifier("configure-api")
                }
            } else {
                Button { openPanel(.providers) } label: {
                    HStack(spacing: 10) {
                        Label("配置你的 API", systemImage: "slider.horizontal.3").font(.headline)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
                    }
                    .padding(16).background(Theme.card).cornerRadius(16)
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.hairline, lineWidth: 0.75))
                }.accessibilityIdentifier("configure-api")
            }
            Text("密钥保存在设备 Keychain，聊天记录保存在本机。").font(.caption).foregroundColor(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func quickPromptChip(_ text: String, icon: String) -> some View {
        Button { store.setDraft(text) } label: {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 13)).foregroundColor(Theme.accent)
                Text(text).font(.subheadline).foregroundColor(.primary).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .background(Theme.card).cornerRadius(13)
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(Theme.hairline, lineWidth: 0.5))
        }.buttonStyle(PlainButtonStyle())
    }
    private var modelPicker: some View {
        ModelSelectionPanel(dismiss: { sheet = nil }).environmentObject(store)
    }

}
