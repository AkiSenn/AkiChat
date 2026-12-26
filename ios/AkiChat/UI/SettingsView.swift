import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.presentationMode) var presentation
    @State private var deletion: Deletion?
    private enum Deletion: String, Identifiable { case conversation, all; var id: String { rawValue } }
    @State private var sharing: ShareFile?
    @State private var preparing = false
    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    NoticeBanner()
                    GeminiSectionHeader(title: "模型与提示词")
                    Card {
                        NavigationLink(destination: ProvidersView().environmentObject(store)) {
                            GeminiRowLabel(
                                title: "模型与 API Key",
                                subtitle: "\(store.providers.count) 个服务商 · Keychain 密钥存储",
                                symbol: "square.stack.3d.up"
                            )
                        }.buttonStyle(PlainButtonStyle())
                        GeminiDivider()
                        NavigationLink(destination: PromptLibraryView().environmentObject(store)) {
                            GeminiRowLabel(
                                title: "提示词预设与导入导出",
                                subtitle: "全局、服务商、模型与会话多层提示词",
                                symbol: "text.badge.star"
                            )
                        }.buttonStyle(PlainButtonStyle())
                    }
                    GeminiSectionHeader(title: "外观与阅读")
                    Card {
                        Picker("外观模式", selection: setting(\.appearance)) {
                            Text("跟随系统").tag(AppearanceMode.automatic)
                            Text("浅色").tag(AppearanceMode.light)
                            Text("深色").tag(AppearanceMode.dark)
                        }.pickerStyle(SegmentedPickerStyle())
                        GeminiDivider()
                        HStack {
                            Text("正文字号").font(.subheadline)
                            Spacer()
                            Text("\(Int(store.settings.fontSize)) pt").font(.caption).foregroundColor(.secondary)
                        }
                        Slider(value: setting(\.fontSize), in: 13...22, step: 1)
                    }
                    GeminiSectionHeader(title: "对话与生成默认")
                    Card {
                        Text("角色对话中的用户称呼").font(.caption).foregroundColor(.secondary)
                        TextField("默认：旅行者", text: Binding(get: { store.settings.options.roleplayUserName ?? "" }, set: { store.updateGlobalOption(\.roleplayUserName, Optional(String($0.prefix(60)))) })).roundedInputStyle()
                        Text("仅用于角色卡 {{user}} 变量，不改变普通聊天。").font(.caption).foregroundColor(.secondary)
                        GeminiDivider()
                        Text("应用默认 System Prompt").font(.caption).foregroundColor(.secondary)
                        TextEditor(text: setting(\.systemPrompt)).frame(height: 100).roundedInputStyle()
                        GeminiDivider()
                        Toggle("流式响应", isOn: setting(\.streaming))
                        GeminiDivider()
                        HStack {
                            Text("Temperature").font(.subheadline)
                            Spacer()
                            Text(String(format: "%.2f", store.settings.temperature)).font(.caption).foregroundColor(.secondary)
                        }
                        Slider(value: setting(\.temperature), in: 0...2, step: 0.05)
                        HStack {
                            Text("Top P").font(.subheadline)
                            Spacer()
                            Text(String(format: "%.2f", store.settings.topP)).font(.caption).foregroundColor(.secondary)
                        }
                        Slider(value: setting(\.topP), in: 0.05...1, step: 0.05)
                        if store.provider?.kind == .deepSeek && ThinkingPolicy.active(store.provider, store.current) {
                            Text("当前会话开启了 DeepSeek 深度思考，请求会自动忽略 Temperature（Top P 最低 0.95）；此处仍可调整其他服务商的默认采样值。").font(.caption).foregroundColor(.orange)
                        } else if store.provider?.kind == .deepSeek && !ThinkingPolicy.active(store.provider, store.current) && store.provider?.modelID == "deepseek-flash" {
                            Text("当前 DeepSeek Flash 非思考模式不会发送 Top P；此处仍可调整其他服务商的默认采样值。").font(.caption).foregroundColor(.orange)
                        }
                    }
                    GeminiSectionHeader(title: "本地数据", trailing: "\(store.conversations.count) 个会话")
                    Card {
                        Button {
                            preparing = true
                            ShareFile.prepare(.backup(store.exportConversations())) { result in
                                preparing = false
                                switch result {
                                case .success(let file): sharing = file
                                case .failure(let error): store.notice = "备份失败，" + error.localizedDescription
                                }
                            }
                        } label: {
                            GeminiRowLabel(title: preparing ? "正在备份…" : "导出全部会话 JSON", subtitle: "含草稿、图片和会话设定，不含服务商密钥", symbol: "square.and.arrow.up", showChevron: false)
                        }.buttonStyle(PlainButtonStyle()).disabled(preparing)
                        GeminiDivider()
                        Button { deletion = .conversation } label: {
                            GeminiRowLabel(title: "清空当前会话", symbol: "eraser", destructive: true, showChevron: false)
                        }.buttonStyle(PlainButtonStyle())
                        GeminiDivider()
                        Button { deletion = .all } label: {
                            GeminiRowLabel(title: "删除全部聊天记录", symbol: "trash", destructive: true, showChevron: false)
                        }.buttonStyle(PlainButtonStyle())
                    }
                    GeminiSectionHeader(title: "关于")
                    Card {
                        HStack(spacing: 12) {
                            ZStack {
                                Circle().fill(Theme.selectedPill).frame(width: 40, height: 40)
                                GeminiSparkleView(size: 20)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text("AkiChat " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.2.0")).font(.system(size: 16, weight: .semibold))
                                Text("Created by AkiSenn · MIT License").font(.caption).foregroundColor(.secondary)
                            }
                        }
                        Text("为 iPhone 与长久使用而写。原生 SwiftUI/UIKit，无登录、无遥测、无第三方运行时依赖。")
                            .font(.caption).foregroundColor(.secondary)
                        GeminiDivider()
                        NavigationLink(destination: LicenseView()) {
                            GeminiRowLabel(title: "关于与开源许可证", symbol: "doc.text")
                        }.buttonStyle(PlainButtonStyle())
                        GeminiDivider()
                        Link(destination: URL(string: "https://github.com/AkiSenn/akichat")!) {
                            GeminiRowLabel(title: "项目源码", subtitle: "github.com/AkiSenn/AkiChat", symbol: "link")
                        }
                    }
                }.padding(16)
            }.background(Theme.background.edgesIgnoringSafeArea(.all)).navigationTitle("设置").navigationBarTitleDisplayMode(.inline)
                .navigationBarItems(trailing: Button("完成") { presentation.wrappedValue.dismiss() })
        }.navigationViewStyle(StackNavigationViewStyle())
            .alert(item: $deletion) { kind in
                Alert(title: Text(kind == .all ? "删除全部聊天记录？" : "清空当前会话？"), message: Text("无法撤销，建议先导出备份。"), primaryButton: .destructive(Text("删除")) {
                    if kind == .all { store.clearAll() } else { store.clearCurrent() }
                }, secondaryButton: .cancel(Text("取消")))
            }
            .sheet(item: $sharing) { ShareSheet(url: $0.url, onFailure: { store.notice = "分享失败，请检查可用空间或换一个保存位置。" }).applyAppAppearance(store.settings.appearance) }
    }
    private func setting<T>(_ path: WritableKeyPath<AppSettings, T>) -> Binding<T> {
        Binding(get: { store.settings[keyPath: path] }, set: { store.updateSetting(path, $0) })
    }
}

struct LicenseView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("独立原生重写").font(.title2).bold()
                Text("Created by AkiSenn\nBuilt with OpenAI Codex").font(.headline)
                Text("仅参考 Chatbox 的通用功能理念，没有移植 React、Electron、组件、图标或其他实现。Chatbox Community Edition 为 GPL-3.0，本应用独立代码为 MIT。")
                Text("没有第三方 Swift 包。使用 Apple 系统框架。构建工具及其许可证详见仓库 THIRD_PARTY_NOTICES.md。")
                Text(Bundle.main.url(forResource: "LICENSE", withExtension: "txt").flatMap { try? String(contentsOf: $0) } ?? "MIT License — Copyright (c) 2026 AkiSenn")
                    .font(.system(size: 12, design: .monospaced))
            }.padding(20)
        }.navigationTitle("关于与许可证")
    }
}
