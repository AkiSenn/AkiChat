import SwiftUI

struct ProvidersView: View {
    @EnvironmentObject var store: AppStore
    var onConfigured: (() -> Void)?
    @State private var editing: Provider?
    @State private var deleting: Provider?
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                NoticeBanner()
                Button { editing = Provider.newCompatible } label: {
                    GeminiPrimaryLabel(title: "添加 API 服务商", symbol: "plus")
                }
                .buttonStyle(PlainButtonStyle())
                .accessibilityIdentifier("add-api-provider")
                GeminiSectionHeader(title: "已配置服务商", trailing: "\(store.providers.count) 个")
                ForEach(store.providers) { p in
                    let count = store.models(for: p.id).count
                    Card {
                        Button { editing = p } label: {
                            GeminiRowLabel(
                                title: p.name,
                                subtitle: p.modelID.isEmpty ? "尚未选择默认模型 · 点击配置地址与密钥" : "默认模型 · " + p.modelID,
                                symbol: "server.rack"
                            )
                        }.buttonStyle(PlainButtonStyle())
                        GeminiDivider()
                        NavigationLink(destination: ModelsView(providerID: p.id).environmentObject(store)) {
                            GeminiRowLabel(
                                title: "\(p.name) 模型库",
                                subtitle: count > 0 ? "已缓存 \(count) 个模型，支持搜索、收藏与能力覆盖" : "刷新或手动添加模型",
                                symbol: "square.stack",
                                trailingText: count > 0 ? "\(count)" : nil
                            )
                        }.buttonStyle(PlainButtonStyle())
                    }.contextMenu { Button { deleting = p } label: { Label("删除服务商", systemImage: "trash") } }
                }
                GeminiSectionHeader(title: "快速添加预设")
                Card {
                    Button {
                        var p = Provider.openAI; p.id = UUID(); p.apiKeyReference = UUID().uuidString; editing = p
                    } label: {
                        GeminiRowLabel(title: "添加 OpenAI 预设", subtitle: "https://api.openai.com · 官方兼容格式", symbol: "sparkles")
                    }.buttonStyle(PlainButtonStyle())
                    GeminiDivider()
                    Button {
                        var p = Provider.workBuddy; p.id = UUID(); p.apiKeyReference = UUID().uuidString; editing = p
                    } label: {
                        GeminiRowLabel(title: "添加 WorkBuddy2API Hub", subtitle: "支持网关模型发现、推理档位与局域网", symbol: "network")
                    }.buttonStyle(PlainButtonStyle())
                }
                Text("每个服务商拥有独立模型目录；长按卡片可删除服务商。密钥仅保存到 Keychain。")
                    .font(.caption).foregroundColor(.secondary).padding(.horizontal, 6)
            }.padding(16)
        }.background(Theme.background.edgesIgnoringSafeArea(.all)).navigationTitle("API 服务商").navigationBarTitleDisplayMode(.inline)
            .sheet(item: $editing) { ProviderEditor(provider: $0, onConfigured: onConfigured).environmentObject(store).applyAppAppearance(store.settings.appearance) }
            .alert(item: $deleting) { p in
                Alert(title: Text("删除 \(p.name)？"), message: Text("对应密钥也会删除，相关会话将切换至另一个配置。"), primaryButton: .destructive(Text("删除")) {
                    do { try store.deleteProvider(p.id) } catch { store.notice = error.localizedDescription }
                }, secondaryButton: .cancel(Text("取消")))
            }
    }
}

struct ProviderEditor: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.presentationMode) var presentation
    @State var provider: Provider
    var onConfigured: (() -> Void)?
    @State private var saved = false
    @State private var advanced = false
    @State private var key = ""
    @State private var deleteKey = false
    @State private var headers = ""
    @State private var status = ""
    @State private var testing = false
    @State private var client: ChatTransport?
    @State private var testID: UUID?
    var body: some View {
        NavigationView {
            Group {
                if saved {
                    ModelsView(providerID: provider.id, title: "选择默认模型", selecting: true, choosingDefault: true, onSelect: {
                        presentation.wrappedValue.dismiss(); onConfigured?()
                    })
                    .navigationBarItems(leading: Button("稍后选择") { presentation.wrappedValue.dismiss() })
                } else { editor }
            }
        }.navigationViewStyle(StackNavigationViewStyle())
            .onAppear {
                if let data = try? JSONSerialization.data(withJSONObject: provider.customHeaders, options: [.prettyPrinted, .sortedKeys]) { headers = String(data: data, encoding: .utf8) ?? "{}" }
            }
            .onChange(of: provider.kind) { kind in
                guard !store.providers.contains(where: { $0.id == provider.id }) else { return }
                var options = provider.options
                if kind == .deepSeek {
                    options.supportsTools = true; options.supportsPrefix = true
                    options.tokenLimitField = nil; options.sendSamplingParameters = nil; options.workBuddy = nil
                    options.contextWindow = max(options.contextWindow, 1048576); options.outputLimit = max(options.outputLimit, 32768)
                    provider.requestsStreamingUsage = true
                } else if kind == .workBuddy {
                    options.supportsTools = true; options.supportsPrefix = false
                    options.tokenLimitField = .maxTokens; options.sendSamplingParameters = false
                    options.workBuddy = options.workBuddy ?? WorkBuddyOptions()
                    provider.requestsStreamingUsage = true
                } else {
                    options.supportsPrefix = false; options.tokenLimitField = nil
                    options.sendSamplingParameters = nil; options.workBuddy = nil
                    options.contextWindow = min(options.contextWindow, 128000); options.outputLimit = min(options.outputLimit, 16384)
                    provider.requestsStreamingUsage = false
                }
                provider.options = options
            }
            .onDisappear { cancelTest() }
    }
    private var editor: some View {
            ScrollView {
                VStack(spacing: 16) {
                    Card {
                        field("服务商名称", text: $provider.name, id: "provider-name")
                        field("API Base URL", text: $provider.baseURL, id: "provider-url")
                        Text("填写名称、地址和密钥，保存后即可获取模型。支持根地址、/v1 或完整聊天路径。").font(.caption).foregroundColor(.secondary)
                        Text("API Key").font(.caption).foregroundColor(.secondary)
                        SecureField("填写密钥；编辑时留空保留", text: $key).autocapitalization(.none).disableAutocorrection(true).roundedInputStyle().accessibilityIdentifier("provider-key")
                        Text("密钥仅保存在设备 Keychain，不会显示、导出或写入日志。").font(.caption).foregroundColor(.secondary)
                    }
                    Button(action: save) {
                        GeminiPrimaryLabel(title: "保存并获取模型", symbol: "checkmark")
                    }.buttonStyle(PlainButtonStyle()).disabled(testing).accessibilityIdentifier("save-discover-models")
                    if !status.isEmpty { Text(status).font(.footnote).foregroundColor(.red).accessibilityIdentifier("provider-status") }
                    DisclosureGroup("高级兼容设置", isExpanded: $advanced) { advancedOptions }.padding(.vertical, 8)
                }.padding(18)
            }.background(Theme.background.edgesIgnoringSafeArea(.all)).navigationTitle("配置 API 服务商").navigationBarTitleDisplayMode(.inline)
                .navigationBarItems(leading: Button("取消") { cancelTest(); presentation.wrappedValue.dismiss() })
    }
    private var advancedOptions: some View {
        VStack(spacing: 16) {
        Card {
            Text("模型可在保存后选择；以下默认值仅用于兼容旧配置。").font(.caption).foregroundColor(.secondary)
            field("默认模型 ID（可选）", text: $provider.modelID)
            field("默认模型显示名称（可选）", text: $provider.displayName)
            field("Chat Completions 路径", text: $provider.options.chatPath)
            field("Models 路径", text: $provider.options.modelsPath)
            Picker("适配方式", selection: $provider.kind) {
                Text("OpenAI 兼容").tag(ProviderKind.openAI)
                Text("DeepSeek 官方格式").tag(ProviderKind.deepSeek)
                Text("WorkBuddy2API Hub").tag(ProviderKind.workBuddy)
            }.pickerStyle(SegmentedPickerStyle())
            Text("支持填写根地址、/v1 或完整 /chat/completions 路径。").font(.caption).foregroundColor(.secondary)
            if provider.kind == .workBuddy {
                Toggle("允许本地 HTTP（仅局域网）", isOn: Binding(
                    get: { provider.options.workBuddy?.allowLANHTTP ?? false },
                    set: { var options = provider.options; var hub = options.workBuddy ?? WorkBuddyOptions(); hub.allowLANHTTP = $0; options.workBuddy = hub; provider.options = options }
                ))
                Text("开启后 Key、聊天和图片会以明文发送，仅用于你主动信任的私有 IP 或 .local 地址。使用系统 TLS 验证，未开放公网 HTTP。iOS 首次连接可能询问本地网络权限。").font(.caption).foregroundColor(.secondary)
            }
        }
        Card {
            if provider.kind == .workBuddy { Text("填写 Hub 管理面板生成的网关 API Key；不是面板密码或上游 OAuth 凭据。").font(.caption).foregroundColor(.secondary) }
            Toggle("删除已保存密钥", isOn: $deleteKey)
            Text("密钥不会显示、导出或写入日志。API 测试将发送一条简短请求，可能产生少量费用。")
                .font(.caption).foregroundColor(.secondary)
        }
        Card {
            Text("模型能力").font(.headline)
            Toggle("支持图片理解", isOn: $provider.supportsVision)
            Toggle("支持深度思考", isOn: $provider.supportsThinking)
            Toggle("支持流式响应", isOn: $provider.supportsStreaming)
            Toggle("请求流式 Token usage 扩展", isOn: $provider.requestsStreamingUsage)
            Toggle("支持 Function Calling", isOn: $provider.options.supportsTools)
            Toggle("支持 System Prompt", isOn: $provider.options.supportsSystem)
            Toggle("支持 Prefix Beta", isOn: $provider.options.supportsPrefix)
            LabeledMenuRow("输出预算字段") {
                Picker("输出预算字段", selection: $provider.options.tokenLimitField) {
                    Text("自动适配").tag(nil as OutputTokenField?)
                    Text("max_tokens").tag(Optional(OutputTokenField.maxTokens))
                    Text("max_completion_tokens").tag(Optional(OutputTokenField.maxCompletionTokens))
                }
            }
            Toggle("发送采样参数", isOn: Binding(get: {
                let host = URL(string: provider.baseURL.trimmingCharacters(in: .whitespacesAndNewlines))?.host?.lowercased()
                return provider.options.sendSamplingParameters ?? (provider.kind != .workBuddy && host != "api.openai.com")
            }, set: { provider.options.sendSamplingParameters = $0 }))
            Stepper("超时：\(Int(provider.options.timeout)) 秒", value: $provider.options.timeout, in: 10...300, step: 10)
            Stepper("上下文：\(provider.options.contextWindow) tokens", value: $provider.options.contextWindow, in: 4096...1048576, step: 4096)
            Stepper("最大输出：\(provider.options.outputLimit) tokens", value: $provider.options.outputLimit, in: 256...131072, step: 256)
            Text("Hub 发送标准 reasoning_effort，不发送 DeepSeek 私有 thinking；其他 OpenAI 兼容服务商默认不发送两者。").font(.caption).foregroundColor(.secondary)
            Text("自定义非敏感 Headers（JSON 对象）").font(.caption)
            TextEditor(text: $headers).frame(height: 80).font(.system(size: 12, design: .monospaced)).roundedInputStyle()
        }
        Card {
            Text("Provider 默认提示词").font(.headline)
            TextEditor(text: $provider.options.systemPrompt).frame(height: 90).roundedInputStyle()
            PresetSelection(selected: $provider.options.presetIDs, presets: store.settings.options.presets)
        }
        Card {
            Button(testing ? "取消测试" : "测试连接和密钥") { if testing { cancelTest() } else { test() } }
            if testing { ProgressView() }
        }
        }
    }
    private func field(_ title: String, text: Binding<String>, id: String = "") -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundColor(.secondary)
            TextField(title, text: text).autocapitalization(.none).disableAutocorrection(true).roundedInputStyle().accessibilityIdentifier(id)
        }
    }
    private func validated() throws -> Provider {
        var result = provider
        result.name = result.name.trimmingCharacters(in: .whitespacesAndNewlines)
        result.baseURL = result.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        result.modelID = result.modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        result.displayName = result.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try Endpoint.chatURL(result.baseURL, path: result.options.chatPath, allowLANHTTP: result.kind == .workBuddy && (result.options.workBuddy?.allowLANHTTP ?? false))
        let data = Data((headers.isEmpty ? "{}" : headers).utf8)
        guard let value = try JSONSerialization.jsonObject(with: data) as? [String: String], value.keys.allSatisfy(RequestBuilder.safeHeader) else {
            throw AppError.validation("Header 必须是字符串 JSON 对象，且不得包含认证、Cookie、Key、Token 或 Secret。")
        }
        result.customHeaders = value
        return result
    }
    private func save() {
        do {
            let value = try validated()
            try store.saveProvider(value, newKey: key, deleteKey: deleteKey)
            key = ""; status = ""
            if deleteKey { presentation.wrappedValue.dismiss() } else { saved = true }
        }
        catch { status = error.localizedDescription }
    }
    private func cancelTest() { testID = nil; client?.cancel(); client = nil; testing = false }
    private func test() {
        do {
            guard !deleteKey else { throw AppError.validation("取消删除密钥后再测试") }
            var p = try validated()
            let models = store.models(for: p.id)
            let selectedID = store.current?.providerID == p.id ? store.current?.options.modelID : nil
            let testModel = p.modelID.isEmpty ? (models.first(where: { $0.id == selectedID }) ?? models.first) : models.first(where: { $0.id == p.modelID })
            if let model = testModel { p = model.apply(to: p) }
            let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
            let apiKey: String
            if trimmedKey.isEmpty { apiKey = try KeychainStore.read(p.apiKeyReference) ?? "" }
            else { apiKey = trimmedKey }
            guard !p.modelID.isEmpty else { status = "请先保存地址和密钥以发现模型，再选择模型测试。"; return }
            var c = Conversation(providerID: p.id); c.thinking = false
            c.messages = [Message(role: .user, content: "Reply with OK.")]
            var settings = AppSettings(); settings.systemPrompt = ""; settings.maxTokens = 256
            let request = try RequestBuilder.make(provider: p, key: apiKey, conversation: c, settings: settings, stream: false)
            let token = UUID(); testID = token; testing = true; status = "正在测试…"
            let client = ChatTransport(); self.client = client
            client.start(request: request, stream: false, onUpdate: { _ in }, completion: { result in
                guard testID == token else { return }
                testing = false; self.client = nil; testID = nil
                switch result {
                case .success: status = "连接成功，密钥与模型可用。请点击保存。"
                case .failure(let error): status = error.localizedDescription
                }
            })
        } catch { status = error.localizedDescription }
    }
}
