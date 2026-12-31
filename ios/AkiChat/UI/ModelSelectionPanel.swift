import SwiftUI

struct ModelSelectionPanel: View {
    @EnvironmentObject var store: AppStore
    let dismiss: () -> Void
    @State private var query = ""
    @State private var favoritesOnly = false
    private var matchingProviders: [Provider] {
        store.providers.filter { provider in
            let providerQuery = provider.name.localizedCaseInsensitiveContains(query) ? "" : query
            if favoritesOnly {
                return !store.filteredModels(for: provider.id, query: providerQuery, favoritesOnly: true).isEmpty
            }
            return query.isEmpty || provider.name.localizedCaseInsensitiveContains(query) || !store.filteredModels(for: provider.id, query: query).isEmpty
        }
    }
    var body: some View {
        let matches = matchingProviders
        return NavigationView {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    NoticeBanner()
                    if store.provider == nil, let pin = store.current?.options.modelID, !pin.isEmpty {
                        Text("列表中暂未找到固定模型「\(pin)」。请刷新对应服务商的列表，或选择其他模型。")
                            .font(.footnote).foregroundColor(.secondary)
                            .accessibilityIdentifier("model-pin-unresolved")
                    }
                    GeminiSearchBar(placeholder: "搜索模型或服务商", text: $query, identifier: "model-search")
                    HStack(spacing: 10) {
                        Button { favoritesOnly.toggle() } label: {
                            HStack(spacing: 5) {
                                Image(systemName: favoritesOnly ? "star.fill" : "star").font(.system(size: 12))
                                Text("只看收藏").font(.system(size: 13, weight: .medium))
                            }
                            .foregroundColor(favoritesOnly ? Theme.accent : .secondary)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(favoritesOnly ? Theme.selectedPill : Theme.card)
                            .clipShape(Capsule())
                        }.buttonStyle(PlainButtonStyle()).accessibilityIdentifier("model-favorites-only")
                        Spacer()
                        NavigationLink(destination: ProvidersView(onConfigured: dismiss).environmentObject(store)) {
                            HStack(spacing: 5) {
                                Image(systemName: "slider.horizontal.3").font(.system(size: 12))
                                Text("管理服务商（\(store.providers.count)）").font(.system(size: 13, weight: .medium))
                                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundColor(.secondary)
                            }
                            .foregroundColor(.primary)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(Theme.card)
                            .clipShape(Capsule())
                        }.buttonStyle(PlainButtonStyle())
                    }
                    if store.isGenerating { Text("请先停止生成，再切换模型。").font(.caption).foregroundColor(.orange) }
                    if matches.isEmpty {
                        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text(favoritesOnly ? "收藏中没有匹配的模型。可清空搜索或关闭“只看收藏”。" : "没有匹配的模型或服务商。请更换关键词。")
                                .font(.footnote).foregroundColor(.secondary).padding(.horizontal, 6)
                        } else if favoritesOnly {
                            Text("还没有收藏的模型。关闭“只看收藏”后可点星标收藏常用模型。").font(.footnote).foregroundColor(.secondary).padding(.horizontal, 6)
                        }
                    }
                    ForEach(matches) { provider in
                        ProviderModelSection(provider: provider, query: query, favoritesOnly: favoritesOnly, dismiss: dismiss)
                    }
                }.padding(16)
            }.background(Theme.background.edgesIgnoringSafeArea(.all))
                .navigationTitle("选择模型").navigationBarTitleDisplayMode(.inline)
                .navigationBarItems(trailing: Button("完成", action: dismiss))
        }.navigationViewStyle(StackNavigationViewStyle())
    }
}

private struct ProviderModelSection: View {
    @EnvironmentObject var store: AppStore
    let provider: Provider
    let query: String
    let favoritesOnly: Bool
    let dismiss: () -> Void
    var body: some View {
        let models = store.filteredModels(for: provider.id, query: provider.name.localizedCaseInsensitiveContains(query) ? "" : query, favoritesOnly: favoritesOnly)
        let selectedProviderID = store.current?.providerID
        let selectedModelID = store.current?.options.modelID ?? provider.modelID
        return LazyVStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(provider.name).font(.headline).lineLimit(1)
                Text("\(models.count)").font(.caption2).foregroundColor(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 2).background(Theme.card).cornerRadius(6)
                Spacer()
                Button {
                    if store.refreshingModels.contains(provider.id) { store.cancelModelRefresh(provider.id) }
                    else { store.refreshModels(provider.id) }
                } label: {
                    Text(store.refreshingModels.contains(provider.id) ? "取消" : "刷新")
                        .font(.caption).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                NavigationLink(destination: ModelsView(providerID: provider.id).environmentObject(store)) {
                    Text("模型库").font(.caption).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }.accessibilityLabel(Text(provider.name + " 模型库"))
            }
            if models.isEmpty {
                Text("暂无匹配模型；可在模型库中刷新或手动添加。").font(.caption).foregroundColor(.secondary)
            }
            ForEach(models) { model in
                modelRow(model, selected: selectedProviderID == provider.id && selectedModelID == model.id)
            }
            if let error = store.modelErrors[provider.id] { Text(error).font(.caption).foregroundColor(.secondary) }
            if store.refreshingModels.contains(provider.id) { ProgressView("正在同步模型") }
        }
    }
    private func modelRow(_ model: ModelRecord, selected: Bool) -> some View {
        let displayTitle = model.name == ProviderNaming.legacyFlashName ? model.id : model.name
        let vision = model.overrides.vision ?? model.discovered.vision ?? false
        let thinking = provider.wire != .messages && (model.overrides.thinking ?? model.discovered.thinking ?? false)
        let tools = provider.wire == .chat && (model.overrides.tools ?? model.discovered.tools ?? false)
        let contextLabel = formattedContext(model.contextWindowOverride ?? model.contextWindow)
        return HStack(spacing: 6) {
            Button {
                store.selectModel(providerID: provider.id, modelID: model.id)
                dismiss()
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(displayTitle).font(.subheadline).fontWeight(.semibold).lineLimit(1)
                        if displayTitle != model.id {
                            Text(model.id).font(.caption).foregroundColor(.secondary).lineLimit(1)
                        }
                        if vision || thinking || tools || contextLabel != nil || model.manual {
                            HStack(spacing: 8) {
                                if thinking { badge(symbol: "sparkles", text: "思考") }
                                if vision { badge(symbol: "eye", text: "图片") }
                                if tools { badge(symbol: "wrench.and.screwdriver", text: "工具") }
                                if let ctx = contextLabel { Text(ctx).font(.caption2).foregroundColor(.secondary) }
                                if model.manual { Text("手动").font(.caption2).foregroundColor(Theme.accent) }
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if selected {
                        Image(systemName: "checkmark.circle.fill").foregroundColor(Theme.accent).accessibilityLabel("当前模型")
                    }
                }.foregroundColor(.primary).padding(.vertical, 10).padding(.leading, 14)
                    .frame(minHeight: 44).contentShape(Rectangle())
            }.disabled(store.isGenerating).accessibilityIdentifier("choose-model-" + model.id)
            Button {
                var updated = model; updated.favorite.toggle(); store.saveModel(updated, providerID: provider.id)
            } label: {
                Image(systemName: model.favorite ? "star.fill" : "star")
                    .foregroundColor(model.favorite ? .yellow : .secondary)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel(model.favorite ? "取消收藏" : "收藏模型")
        }
        .background(selected ? Theme.selectedPill.opacity(0.65) : Theme.card).cornerRadius(18)
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(selected ? Theme.accent.opacity(0.45) : Color.clear, lineWidth: 1))
    }
    private func badge(symbol: String, text: String) -> some View {
        HStack(spacing: 2) {
            Image(systemName: symbol).font(.system(size: 9))
            Text(text).font(.caption2)
        }.foregroundColor(.secondary)
    }
    private func formattedContext(_ tokens: Int?) -> String? {
        guard let tokens = tokens, tokens > 0 else { return nil }
        if tokens >= 1_000_000 { return "\(tokens / 1_000_000)M" }
        if tokens >= 1000 { return "\(tokens / 1000)K" }
        return "\(tokens)"
    }
}
