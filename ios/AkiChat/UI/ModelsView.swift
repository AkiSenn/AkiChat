import SwiftUI

struct ModelsView: View {
    @EnvironmentObject var store: AppStore
    let providerID: UUID
    var title = "模型库"
    var selecting = false
    var choosingDefault = false
    var onSelect: (() -> Void)?
    @State private var query = ""
    @State private var selectionError = ""
    @State private var editing: ModelRecord?
    @State private var deleting: ModelRecord?
    var sorted: [ModelRecord] {
        store.filteredModels(for: providerID, query: query)
    }
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                NoticeBanner()
                if choosingDefault {
                    Text("API 已保存。选择一个默认模型后即可开始聊天，也可稍后从首页顶部切换。获取模型列表不会发送聊天请求，不代表所列模型均已通过聊天验证。").font(.subheadline).foregroundColor(.secondary)
                }
                if store.refreshingModels.contains(providerID) { ProgressView("正在获取模型…") }
                if !selectionError.isEmpty { Text(selectionError).foregroundColor(.red) }
                GeminiSearchBar(placeholder: "搜索模型名称或 ID", text: $query, identifier: "model-library-search")
                HStack(spacing: 10) {
                    Button {
                        if store.refreshingModels.contains(providerID) { store.cancelModelRefresh(providerID) } else { store.refreshModels(providerID) }
                    } label: {
                        GeminiTonalLabel(title: store.refreshingModels.contains(providerID) ? "取消刷新" : "重新获取模型", symbol: "arrow.clockwise")
                    }.buttonStyle(PlainButtonStyle())
                    Spacer()
                    Button { var m = ModelRecord(id: "", name: ""); m.manual = true; editing = m } label: {
                        GeminiTonalLabel(title: "手动添加", symbol: "plus")
                    }.buttonStyle(PlainButtonStyle()).accessibilityIdentifier("add-manual-model")
                }
                if let date = store.catalogs.first(where: { $0.id == providerID })?.syncedAt {
                    HStack { Text("上次同步"); Text(date, style: .date); Text(date, style: .time) }.font(.caption).foregroundColor(.secondary).padding(.horizontal, 4)
                } else { Text("尚未同步；接口不可用时仍可使用本地模型。").font(.caption).foregroundColor(.secondary).padding(.horizontal, 4) }
                if let issue = store.modelIssues[providerID] { Text(issue.message).font(.footnote).foregroundColor(issue.kind == .unsupported ? .secondary : .red).accessibilityIdentifier("model-discovery-issue") }
                if sorted.isEmpty && !store.refreshingModels.contains(providerID) {
                    Text(store.models(for: providerID).isEmpty
                         ? "暂无模型。可以重新获取，或点击“手动添加”填写服务商提供的模型 ID；手动模型与自动获取的模型可以共存。"
                         : "没有匹配的模型。请清空搜索或更换关键词。")
                        .font(.footnote).foregroundColor(.secondary)
                }
                ForEach(sorted) { model in
                    Card {
                        HStack(alignment: .center, spacing: 8) {
                            Button {
                                if selecting {
                                    do {
                                        if choosingDefault { try store.chooseDefaultModel(providerID: providerID, modelID: model.id) }
                                        else { store.selectModel(providerID: providerID, modelID: model.id) }
                                        onSelect?()
                                    } catch { selectionError = error.localizedDescription }
                                } else { editing = model }
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(model.name == ProviderNaming.legacyFlashName ? model.id : model.name).font(.system(size: 15, weight: .semibold)).foregroundColor(.primary)
                                    Text(model.id).font(.caption).foregroundColor(.secondary)
                                    Text((model.contextWindowOverride ?? model.contextWindow).map { "上下文 \($0) tokens" } ?? "上下文容量未声明，可手动覆盖")
                                        .font(.caption2).foregroundColor(.secondary)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }.buttonStyle(PlainButtonStyle()).disabled(store.isGenerating && selecting).accessibilityIdentifier("setup-model-" + model.id)
                            Button { var m = model; m.favorite.toggle(); store.saveModel(m, providerID: providerID) } label: {
                                Image(systemName: model.favorite ? "star.fill" : "star")
                                    .foregroundColor(model.favorite ? .yellow : .secondary)
                                    .frame(width: 44, height: 44)
                            }.accessibilityLabel(model.favorite ? "取消收藏" : "收藏模型")
                        }
                    }.contextMenu {
                        Button("编辑能力与提示词") { editing = model }
                        if model.manual { Button("删除自定义模型") { deleting = model } }
                    }
                }
                Text("未知能力保持未声明，不推断图片、思考或工具支持。长按模型可覆盖能力、排序与提示词。").font(.caption).foregroundColor(.secondary).padding(.horizontal, 4)
            }.padding(16)
        }.background(Theme.background.edgesIgnoringSafeArea(.all)).navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .sheet(item: $editing) { ModelEditor(model: $0, providerID: providerID).environmentObject(store).applyAppAppearance(store.settings.appearance) }
            .alert(item: $deleting) { model in
                Alert(title: Text("删除自定义模型？"), message: Text(model.id), primaryButton: .destructive(Text("删除")) { store.deleteModel(model.id, providerID: providerID) }, secondaryButton: .cancel(Text("取消")))
            }
    }
}

struct ModelEditor: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.presentationMode) var presentation
    @State var model: ModelRecord
    let providerID: UUID
    private let originalID: String
    @State private var effortText: String
    @State private var error = ""
    init(model: ModelRecord, providerID: UUID) {
        _model = State(initialValue: model)
        self.providerID = providerID
        self.originalID = model.id
        _effortText = State(initialValue: model.effortOverride?.joined(separator: ", ") ?? "")
    }
    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 16) {
                    basicCard
                    capabilityCard
                    promptCard
                }.padding(18)
            }.background(Theme.background.edgesIgnoringSafeArea(.all)).navigationTitle("编辑模型").navigationBarTitleDisplayMode(.inline)
                .navigationBarItems(leading: Button("取消") { presentation.wrappedValue.dismiss() }, trailing: Button("保存", action: save))
        }.navigationViewStyle(StackNavigationViewStyle())
    }
    private var basicCard: some View {
        Card {
            TextField("模型 ID", text: Binding(get: { model.id }, set: { model.id = $0; error = "" })).autocapitalization(.none).disableAutocorrection(true).disabled(!model.manual).roundedInputStyle().accessibilityIdentifier("manual-model-id")
            if !error.isEmpty { Text(error).foregroundColor(.red).accessibilityIdentifier("model-id-error") }
            TextField("显示名称", text: $model.name).roundedInputStyle()
            Stepper("排序权重：\(model.order)", value: $model.order, in: -100...100)
            Toggle("收藏", isOn: $model.favorite)
            OptionalNumberField(title: "覆盖上下文容量（留空使用元数据）", value: $model.contextWindowOverride, range: 1...4000000)
            OptionalNumberField(title: "覆盖输出上限（留空使用元数据）", value: $model.outputLimitOverride, range: 1...4000000)
            Text("服务端容量：\(model.contextWindow.map(String.init) ?? "未知") / 输出 \(model.outputLimit.map(String.init) ?? "未知")").font(.caption).foregroundColor(.secondary)
        }
    }
    private var capabilityCard: some View {
        Card {
            Text("能力覆盖：自动 / 开启 / 关闭").font(.headline)
            capability("图片", path: \.vision)
            capability("思考", path: \.thinking)
            capability("工具调用", path: \.tools)
            capability("流式", path: \.streaming)
            capability("System Prompt", path: \.systemPrompt)
            capability("Assistant Prefix", path: \.prefix)
            reasoningOverrides
            Text("思考参数由服务商适配层发送；OpenAI 兼容推理模型（如 o3/gpt-5）可在此显式配置档位覆盖，Prefix 仅支持 DeepSeek 官方。").font(.caption).foregroundColor(.secondary)
        }
    }
    private var reasoningOverrides: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("允许关闭思考").font(.subheadline).frame(width: 100, alignment: .leading)
                Picker("允许关闭思考", selection: Binding(get: { model.canDisableThinkingOverride.map { $0 ? 1 : 2 } ?? 0 }, set: { model.canDisableThinkingOverride = $0 == 0 ? nil : $0 == 1 })) {
                    Text("自动").tag(0); Text("开").tag(1); Text("关").tag(2)
                }.pickerStyle(SegmentedPickerStyle())
            }
            Text("推理强度档位覆盖（逗号分隔，留空使用元数据）").font(.caption).foregroundColor(.secondary)
            TextField("例如：low, medium, high", text: $effortText).autocapitalization(.none).disableAutocorrection(true).roundedInputStyle()
            HStack(spacing: 12) {
                Button("套用 low/medium/high") { effortText = "low, medium, high" }.font(.caption)
                if !effortText.isEmpty { Button("清除覆盖") { effortText = "" }.font(.caption).foregroundColor(.secondary) }
            }
        }
    }
    private var promptCard: some View {
        Card {
            Text("模型级 System Prompt").font(.headline)
            TextEditor(text: $model.systemPrompt).frame(height: 100).roundedInputStyle()
            PresetSelection(selected: $model.presetIDs, presets: store.settings.options.presets)
            if !model.effort.isEmpty { Text("服务端推理强度：" + model.effort.joined(separator: ", ")).font(.caption) }
            Text("原始协议元数据").font(.caption)
            Text(model.metadata).font(.system(.caption, design: .monospaced)).foregroundColor(.secondary)
        }
    }
    private func save() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        var model = self.model
        model.id = model.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.id.isEmpty, model.id.count <= 256 else { error = "请输入有效模型 ID"; return }
        if model.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { model.name = model.id }
        let parsedLevels = effortText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty && $0.count <= 32 && $0.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 95 || $0 == 45 } }
        model.effortOverride = parsedLevels.isEmpty ? nil : parsedLevels
        guard store.saveModel(model, providerID: providerID, replacingID: originalID) else {
            error = "该服务商已有此模型 ID。请换一个 ID，或返回模型库编辑已有模型。"
            return
        }
        presentation.wrappedValue.dismiss()
    }
    private func capability(_ title: String, path: WritableKeyPath<ModelCapabilities, Bool?>) -> some View {
        HStack {
            Text(title).font(.subheadline).frame(width: 100, alignment: .leading)
            Picker(title, selection: Binding(get: { model.overrides[keyPath: path].map { $0 ? 1 : 2 } ?? 0 }, set: { model.overrides[keyPath: path] = $0 == 0 ? nil : $0 == 1 })) {
                Text("自动").tag(0); Text("开").tag(1); Text("关").tag(2)
            }.pickerStyle(SegmentedPickerStyle())
        }
    }
}

private struct OptionalNumberField: View {
    let title: String
    @Binding var value: Int?
    let range: ClosedRange<Int>
    @State private var text = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundColor(.secondary)
            NumberPadTextField(placeholder: title, text: $text, onCommit: commit).frame(height: 22).roundedInputStyle()
                .onChange(of: text) { new in
                    let trimmed = new.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty { value = nil }
                    else if let number = Int(trimmed) { value = min(range.upperBound, max(range.lowerBound, number)) }
                }
        }.onAppear { text = value.map(String.init) ?? "" }
            .onChange(of: value) { next in
                let formatted = next.map(String.init) ?? ""
                if text.trimmingCharacters(in: .whitespacesAndNewlines) != formatted { text = formatted }
            }
            .onDisappear(perform: commit)
    }
    private func commit() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { value = nil; text = ""; return }
        if let number = Int(trimmed) {
            let clamped = min(range.upperBound, max(range.lowerBound, number))
            value = clamped; text = String(clamped)
        } else {
            text = value.map(String.init) ?? ""
        }
    }
}

struct PresetSelection: View {
    @Binding var selected: [UUID]
    let presets: [PromptPreset]
    var body: some View {
        ForEach(presets) { p in
            Toggle(p.name + (p.enabled ? "" : "（全局已关闭）"), isOn: Binding(get: { selected.contains(p.id) }, set: { enabled in
                if enabled { if !selected.contains(p.id) { selected.append(p.id) } } else { selected.removeAll { $0 == p.id } }
            })).font(.subheadline)
        }
    }
}
