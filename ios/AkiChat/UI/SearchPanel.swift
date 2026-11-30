import SwiftUI

struct SearchPanel: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.presentationMode) private var presentation
    @State private var adding = false
    @State private var sourceName = "DeepSeek 搜索"
    @State private var key = ""
    @State private var status = ""
    @State private var autoRejectedNotice = false
    @State private var rejectionTick = 0
    private var modeStatus: (text: String, active: Bool) {
        let mode = store.current?.options.searchMode ?? .off
        let ready = mode != .off && store.searchConsent && store.searchCredentialAvailable && (mode != .automatic || store.provider?.options.supportsTools == true)
        switch mode {
        case .off: return ("已关闭", false)
        case .automatic: return (ready ? "自动搜索" : "待就绪", ready)
        case .always: return (ready ? "每次搜索" : "待就绪", ready)
        }
    }
    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    NoticeBanner()
                    modeCard
                    GeminiSectionHeader(title: "来源与凭据")
                    sourceCard
                    GeminiSectionHeader(title: "隐私与授权")
                    privacyCard
                }.padding(16)
            }.background(Theme.background.edgesIgnoringSafeArea(.all))
                .navigationTitle("联网搜索").navigationBarTitleDisplayMode(.inline)
                .navigationBarItems(trailing: Button("完成") { presentation.wrappedValue.dismiss() }.accessibilityIdentifier("search-panel-close"))
        }.navigationViewStyle(StackNavigationViewStyle()).accessibilityIdentifier("search-panel")
    }
    private var modeCard: some View {
        Card {
            HStack(spacing: 12) {
                ZStack {
                    Circle().fill(modeStatus.active ? Theme.selectedPill : Theme.elevated).frame(width: 40, height: 40)
                    Image(systemName: "globe").font(.system(size: 18, weight: .semibold))
                        .foregroundColor(modeStatus.active ? Theme.accent : .secondary)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("搜索模式").font(.system(size: 16, weight: .semibold))
                    Text("按会话独立生效，关闭面板不改变状态").font(.caption).foregroundColor(.secondary)
                }
                Spacer(minLength: 6)
                Text(modeStatus.text)
                    .font(.caption).fontWeight(.semibold)
                    .foregroundColor(modeStatus.active ? Theme.accent : .secondary)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(modeStatus.active ? Theme.selectedPill : Theme.elevated)
                    .clipShape(Capsule())
            }
            GeminiDivider()
            Picker("搜索模式", selection: Binding(get: { store.current?.options.searchMode ?? .off }, set: { next in
                if next == .automatic && store.provider?.options.supportsTools != true {
                    autoRejectedNotice = true
                    rejectionTick += 1
                } else {
                    autoRejectedNotice = false
                    store.setSearchMode(next)
                }
            })) {
                Text("关闭").tag(SearchMode.off)
                Text("自动搜索").tag(SearchMode.automatic).disabled(store.provider?.options.supportsTools != true)
                Text("每次搜索").tag(SearchMode.always)
            }.pickerStyle(SegmentedPickerStyle()).id(rejectionTick).disabled(store.isGenerating).accessibilityIdentifier("search-mode-picker")
            Text("每次消息都搜索：发送前执行真实搜索，再把带链接的参考资料交给当前模型。").font(.caption).foregroundColor(.secondary)
            if store.provider?.options.supportsTools != true {
                Text("当前模型不支持自动工具搜索；可选择每次搜索。客户端预搜索不会伪装成模型主动调用工具。")
                    .font(.footnote).foregroundColor(autoRejectedNotice ? .orange : .secondary).accessibilityIdentifier("search-auto-unavailable")
            }
            if store.isGenerating { Text("正在生成，设置只读；请停止后修改。").font(.caption).foregroundColor(.orange) }
        }
    }
    private var sourceCard: some View {
        Card {
            LabeledMenuRow("DeepSeek 官方搜索") {
                Picker("DeepSeek 官方搜索", selection: Binding(get: { store.settings.options.searchProviderID }, set: { store.selectSearchProvider($0) })) {
                    Text("首个 DeepSeek 官方配置").tag(nil as UUID?)
                    ForEach(store.searchProviders) { Text($0.name).tag(Optional($0.id)) }
                }.accessibilityIdentifier("search-provider-picker").disabled(store.isGenerating)
            }
            Text(store.searchCredentialAvailable ? "搜索使用此来源独立保存的密钥；聊天继续使用当前聊天模型的密钥。" : "尚无可用的搜索密钥，请在下方添加搜索来源。")
                .font(.caption).foregroundColor(store.searchCredentialAvailable ? .secondary : .orange)
            GeminiDivider()
            DisclosureGroup("添加搜索来源", isExpanded: $adding) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("DeepSeek 官方 Search / Fetch · https://api.deepseek.com").font(.caption).foregroundColor(.secondary)
                    TextField("来源名称", text: $sourceName).roundedInputStyle()
                    SecureField("DeepSeek 官方 API Key", text: $key).autocapitalization(.none).disableAutocorrection(true).roundedInputStyle().accessibilityIdentifier("search-api-key")
                    Button {
                        do {
                            try store.saveSearchCredential(name: sourceName, key: key)
                            key = ""; adding = false; status = "搜索来源已保存，密钥仅存于 Keychain。"
                        } catch { status = error.localizedDescription }
                    } label: {
                        GeminiPrimaryLabel(title: "保存搜索密钥", symbol: "key.fill")
                    }.buttonStyle(PlainButtonStyle())
                }.padding(.top, 10)
            }.disabled(store.isGenerating).accessibilityIdentifier("add-search-provider")
            if !status.isEmpty { Text(status).font(.caption).foregroundColor(.secondary) }
            GeminiDivider()
            Stepper("每次最多 \(store.settings.options.searchCount) 个结果", value: Binding(get: { store.settings.options.searchCount }, set: { store.updateGlobalOption(\.searchCount, $0) }), in: 1...10).disabled(store.isGenerating)
            Toggle("允许读取来源网页", isOn: Binding(get: { store.current?.options.fetchTool ?? true }, set: { store.updateConversationOption(\.fetchTool, $0) })).disabled(store.isGenerating)
            if store.current?.options.searchTool == false {
                Button { store.updateConversationOption(\.searchTool, true) } label: {
                    GeminiTonalLabel(title: "恢复搜索查询能力", symbol: "arrow.uturn.backward")
                }.buttonStyle(PlainButtonStyle()).disabled(store.isGenerating)
            }
        }
    }
    private var privacyCard: some View {
        Card {
            Toggle("同意外部搜索", isOn: Binding(get: { store.searchConsent }, set: { store.updateGlobalOption(\.searchConsent, Optional($0)) }))
                .disabled(store.isGenerating).accessibilityIdentifier("search-consent-toggle")
            Text("联网搜索可能将你的查询发送给搜索服务商并产生额外费用；网页读取会发送所选 URL，密钥绝不提供给模型或网页。").font(.caption).foregroundColor(.secondary)
            if !store.searchConsent { Text("尚未授权：不会发起搜索。可在此直接同意或拒绝。").font(.caption).foregroundColor(.orange) }
        }
    }
}
