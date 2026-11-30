import SwiftUI

struct ThinkingPanel: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.presentationMode) private var presentation
    private var statusPill: String {
        guard let p = store.provider, p.supportsThinking, let c = store.current else { return "未声明" }
        if !ThinkingPolicy.active(p, c) { return "已关闭" }
        let level = ThinkingPolicy.effort(p, c) ?? "默认"
        return ThinkingPolicy.forced(p) ? "强制 · \(level)" : "已开启 · \(level)"
    }
    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    NoticeBanner()
                    Card {
                        HStack(spacing: 12) {
                            ZStack {
                                Circle().fill(Theme.selectedPill).frame(width: 40, height: 40)
                                GeminiSparkleView(size: 20, animated: store.isGenerating)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(store.selectedModelLabel).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                                Text(store.providerName).font(.caption).foregroundColor(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 6)
                            Text(statusPill)
                                .font(.caption).fontWeight(.semibold)
                                .foregroundColor(ThinkingPolicy.active(store.provider, store.current) ? Theme.accent : .secondary)
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .background(ThinkingPolicy.active(store.provider, store.current) ? Theme.selectedPill : Theme.elevated)
                                .clipShape(Capsule())
                        }
                        GeminiDivider()
                        ReasoningControls()
                        if store.isGenerating {
                            Text("本轮正在生成，设置只读；请停止后修改。").font(.caption).foregroundColor(.orange)
                        }
                    }
                    if let id = store.current?.providerID {
                        GeminiSectionHeader(title: "模型能力与协议")
                        Card {
                            Button {
                                if store.refreshingModels.contains(id) { store.cancelModelRefresh(id) }
                                else { store.refreshModels(id) }
                            } label: {
                                GeminiRowLabel(
                                    title: store.refreshingModels.contains(id) ? "取消刷新" : "刷新模型能力",
                                    subtitle: store.refreshingModels.contains(id) ? "正在从服务端同步模型元数据…" : "重新读取 /models 声明的推理档位",
                                    symbol: "arrow.clockwise",
                                    showChevron: false
                                )
                            }.buttonStyle(PlainButtonStyle()).disabled(store.isGenerating)
                            if store.refreshingModels.contains(id) { ProgressView() }
                            if let error = store.modelErrors[id] { Text(error).font(.caption).foregroundColor(.secondary) }
                            GeminiDivider()
                            NavigationLink(destination: ModelsView(providerID: id).environmentObject(store)) {
                                GeminiRowLabel(
                                    title: "模型能力与高级兼容设置",
                                    subtitle: "手动覆盖思考开关、推理档位与容量",
                                    symbol: "slider.horizontal.3"
                                )
                            }.buttonStyle(PlainButtonStyle())
                        }
                    }
                    Text("更改仅作用于当前会话。关闭面板不会改变状态，正在执行的请求不受影响。")
                        .font(.caption).foregroundColor(.secondary).padding(.horizontal, 6)
                }.padding(16)
            }.background(Theme.background.edgesIgnoringSafeArea(.all))
                .navigationTitle("深度思考").navigationBarTitleDisplayMode(.inline)
                .navigationBarItems(trailing: Button("完成") { presentation.wrappedValue.dismiss() }.accessibilityIdentifier("thinking-panel-close"))
        }.navigationViewStyle(StackNavigationViewStyle()).accessibilityIdentifier("thinking-panel")
            .onAppear {
                if !store.isGenerating, let p = store.provider, p.options.reasoning?.levels.isEmpty != false {
                    store.refreshModels(p.id, onlyIfNeeded: true)
                }
            }
    }
}
