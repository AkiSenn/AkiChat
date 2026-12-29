import SwiftUI
import UIKit

struct ChatView: View {
    @EnvironmentObject var store: AppStore
    @State private var sheet: ChatSheet?
    @State private var editedText = ""
    @State private var confirmEdit = false
    @State private var editError: String?
    @State private var pendingRetry: UUID?
    @State private var showDrawer = false
    @GestureState private var drawerDrag: CGFloat = 0
    @State private var canPresentNoticeAlert = true
    private enum ChatSheet: Identifiable {
        case settings, providers, models, photos(UUID), advanced, thinking, search, characters, roleInfo(CharacterRecord), edit(Message)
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
                    ChatComposer(draft: store.composer, onPhotos: { if let id = store.selectedID { openPanel(.photos(id)) } }, onAdvanced: { openPanel(.advanced) }, onThinking: { openPanel(.thinking) }, onSearch: { openPanel(.search) })
                }
                if showDrawer {
                    Color.black.opacity(0.42).edgesIgnoringSafeArea(.all)
                        .onTapGesture { closeDrawer() }
                        .zIndex(1)
                        .transition(.opacity)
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
                        .zIndex(2)
                        .transition(.opacity)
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
        .alert(isPresented: Binding(get: {
            pendingRetry != nil || (store.notice != nil && sheet == nil && !showDrawer && canPresentNoticeAlert)
        }, set: { visible in
            guard !visible else { return }
            if pendingRetry != nil { pendingRetry = nil } else { store.notice = nil }
        })) {
            if let id = pendingRetry {
                return Alert(title: Text("重新生成这条回答？"),
                             message: Text("将删除这条回答和之后的所有消息。即使新请求失败，这些消息也无法恢复。"),
                             primaryButton: .destructive(Text("删除并重新生成")) {
                                 DispatchQueue.main.async { store.regenerate(from: id, confirmedRemoval: true) }
                             }, secondaryButton: .cancel(Text("取消")))
            }
            return Alert(title: Text("AkiChat"), message: Text(store.notice ?? ""), dismissButton: .default(Text("好")))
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
        case .photos(let owner):
            PhotoPicker(completion: { result in
                switch result {
                case .success(let image): store.addImage(image, to: owner)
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
    private func submitEdit(_ message: Message, confirmedRemoval: Bool = false) {
        editError = nil
        if store.editAndResend(message.id, text: editedText, confirmedRemoval: confirmedRemoval,
                               onValidationError: { editError = $0 }) {
            sheet = nil
        } else if editError == nil {
            editError = "无法重新发送，请检查当前会话。"
        }
    }
    private func editSheet(_ message: Message) -> some View {
        NavigationView {
            VStack(alignment: .leading, spacing: 16) {
                Text("发送后将替换这条消息，删除其后的所有消息。图片会保留。").font(.footnote).foregroundColor(.secondary)
                TextEditor(text: $editedText).roundedInputStyle()
                if let error = editError {
                    Text(error).font(.footnote).foregroundColor(.red)
                }
                Button {
                    if store.retryWouldRemoveLaterTurns(message.id) {
                        confirmEdit = true
                    } else {
                        submitEdit(message)
                    }
                } label: {
                    GeminiPrimaryLabel(title: "编辑并重新发送", symbol: "arrow.up")
                }.buttonStyle(PlainButtonStyle())
                    .accessibilityIdentifier("submit-message-edit")
                    .alert(isPresented: $confirmEdit) {
                        Alert(title: Text("替换这条消息并删除后续对话？"),
                              message: Text("之后的所有提问和回答都将删除，即使请求失败也无法恢复。要保留原对话，请取消并从此处分叉。"),
                              primaryButton: .destructive(Text("删除并重新发送")) {
                                  submitEdit(message, confirmedRemoval: true)
                              }, secondaryButton: .cancel(Text("取消")))
                    }
                    .disabled(editedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && message.images.isEmpty)
            }.padding().background(Theme.background.edgesIgnoringSafeArea(.all))
                .navigationTitle("编辑消息").navigationBarTitleDisplayMode(.inline)
                .navigationBarItems(trailing: Button("取消") { sheet = nil })
        }.navigationViewStyle(StackNavigationViewStyle())
    }
    private var header: some View {
        HStack(spacing: 10) {
            IconButton(symbol: "line.horizontal.3", label: "会话抽屉") {
                openDrawer()
            }
            Button {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                sheet = .models
            } label: {
                HStack(spacing: 8) {
                    GeminiSparkleView(size: 16, animated: store.isGenerating)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(store.current?.character?.snapshot.fields.name ?? store.providerName)
                            .font(.system(size: 15, weight: .semibold)).lineLimit(1)
                        HStack(spacing: 3) {
                            Text((store.current?.character == nil ? "" : store.providerName + " · ") + store.selectedModelLabel)
                                .font(.system(size: 11, weight: .medium)).foregroundColor(.secondary).lineLimit(1)
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundColor(.secondary)
                        }
                    }
                }
                .foregroundColor(.primary)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Theme.card)
                .clipShape(Capsule())
            }.accessibilityIdentifier("model-selector")
            Spacer(minLength: 0)
            if let card = store.current?.character?.snapshot {
                IconButton(symbol: "person.text.rectangle", label: "角色设定") { openPanel(.roleInfo(card)) }
            }
            IconButton(symbol: "square.and.pencil", label: "新建对话") { store.newConversation() }
        }.padding(.horizontal, 14).padding(.vertical, 8).background(Theme.background)
    }
    private var messageList: some View {
        ChatTimelineView(presentation: store.chat, fontSize: store.settings.fontSize,
                         onRetry: { id in
                             if store.retryWouldRemoveLaterTurns(id) { pendingRetry = id }
                             else { store.regenerate(from: id) }
                         },
                         onEdit: { editError = nil; confirmEdit = false; editedText = $0.content; sheet = .edit($0) },
                         onFork: { store.forkConversation($0, through: $1) },
                         welcome: AnyView(welcome), character: store.current?.character.map { CharacterIdentity($0.snapshot) },
                         greetingID: store.current?.character?.greetingMessageID,
                         thinkingExpected: ThinkingPolicy.active(store.provider, store.current),
                         isGenerating: store.isGenerating)
    }
    private var welcome: some View {
        VStack(alignment: .leading, spacing: 20) {
            Spacer().frame(height: 36)
            GeminiSparkleView(size: 38, halo: true)
                .padding(.leading, 4)
            VStack(alignment: .leading, spacing: 6) {
                Text("你好，\n今天想探索什么？")
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .lineSpacing(3)
                    .foregroundColor(.clear)
                    .overlay(
                        Theme.geminiGradient
                            .mask(
                                Text("你好，\n今天想探索什么？")
                                    .font(.system(size: 34, weight: .bold, design: .rounded))
                                    .lineSpacing(3)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            )
                    )
                Text("写作、推理、代码与角色对话，从一句话开始。")
                    .foregroundColor(.secondary).font(.system(size: 15)).lineSpacing(4)
            }
            if !store.hasConfiguredCredential {
                Button { openPanel(.providers) } label: {
                    HStack(spacing: 12) {
                        ZStack {
                            Circle().fill(Theme.geminiGradient).frame(width: 34, height: 34)
                            Image(systemName: "slider.horizontal.3").font(.system(size: 14, weight: .semibold)).foregroundColor(.white)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text("配置你的 API").font(.system(size: 16, weight: .semibold)).foregroundColor(.primary)
                            Text("连接 DeepSeek、OpenAI 或自定义兼容接口").font(.caption).foregroundColor(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
                    }
                    .padding(14).background(Theme.card).cornerRadius(22)
                }.buttonStyle(PlainButtonStyle()).accessibilityIdentifier("configure-api")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    geminiSuggestionCard("梳理思路", subtitle: "帮我拆解一个复杂问题", icon: "list.bullet.indent") {
                        store.applySuggestion("帮我梳理一个复杂问题的思路")
                    }
                    geminiSuggestionCard("润色表达", subtitle: "保留原意，更自然流畅", icon: "wand.and.stars") {
                        store.applySuggestion("润色一段中文表达，保留原意")
                    }
                    geminiSuggestionCard("代码审查", subtitle: "逐行解释并排查潜在问题", icon: "chevron.left.slash.chevron.right") {
                        store.applySuggestion("逐行解释一段代码并找出潜在问题")
                    }
                }.padding(.horizontal, 16).padding(.vertical, 2)
            }.padding(.horizontal, -16)
            if store.hasConfiguredCredential {
                Button { openPanel(.characters) } label: {
                    Label("角色库", systemImage: "person.crop.square")
                        .font(.system(size: 13, weight: .medium)).foregroundColor(.primary)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(Theme.card).clipShape(Capsule())
                }
            }
            Text("密钥保存在设备 Keychain，聊天记录保存在本机。").font(.caption).foregroundColor(.secondary.opacity(0.85))
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func geminiSuggestionCard(_ title: String, subtitle: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(Theme.accent)
                    .frame(width: 32, height: 32)
                    .background(Theme.background)
                    .clipShape(Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 14, weight: .semibold)).foregroundColor(.primary)
                    Text(subtitle).font(.caption).foregroundColor(.secondary).lineLimit(2)
                }
            }
            .padding(14)
            .frame(width: 156, alignment: .leading)
            .background(Theme.card)
            .cornerRadius(20)
        }.buttonStyle(PlainButtonStyle()).accessibilityIdentifier("suggestion-" + icon)
    }
    private var modelPicker: some View {
        ModelSelectionPanel(dismiss: { sheet = nil }).environmentObject(store)
    }

}
