import SwiftUI
import UniformTypeIdentifiers

struct ConversationsView: View {
    var onSelect: (() -> Void)? = nil
    var onSettings: (() -> Void)? = nil
    var onCharacters: (() -> Void)? = nil
    @EnvironmentObject var store: AppStore
    @Environment(\.presentationMode) var presentation
    @State private var query = ""
    @State private var deleting: Conversation?
    @State private var title = ""
    @State private var sheet: ConversationSheet?
    @State private var importing = false
    @State private var preparing = false
    private enum ConversationSheet: Identifiable {
        case rename(Conversation), share(ShareFile)
        var id: UUID {
            switch self { case .rename(let c): return c.id; case .share(let file): return file.id }
        }
    }
    private func preview(_ result: ConversationSearchResult) -> Text {
        if let snippet = result.snippet {
            return Text(snippet.before) + Text(snippet.match).bold().foregroundColor(Theme.accent) + Text(snippet.after)
        }
        let last = result.conversation.messages.last { $0.role != .tool && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return Text(last?.content ?? "一个新的开始")
    }
    private var exportMenu: some View {
        Menu {
            if let current = store.current {
                Button("导出当前会话 Markdown") { export(current, json: false) }
                Button("备份当前会话 JSON") { export(current, json: true) }
            }
            Button("备份全部会话 JSON") { prepare(.backup(store.exportConversations())) }
        } label: {
            Label(preparing ? "正在导出…" : "导出与备份", systemImage: "square.and.arrow.up")
                .font(.subheadline).frame(minHeight: 44).contentShape(Rectangle())
        }.disabled(preparing).accessibilityIdentifier("history-export")
    }
    var body: some View {
        let rows = ConversationSearchResult.results(store.conversations, query: query, live: store.isGenerating ? store.chat : nil)
        return NavigationView {
            ScrollView {
                LazyVStack(spacing: 10) {
                    NoticeBanner()
                    GeminiSearchBar(placeholder: "搜索标题或消息", text: $query, identifier: "history-search", surface: Theme.inputFill)
                    if let onCharacters = onCharacters {
                        Button(action: onCharacters) {
                            HStack(spacing: 10) {
                                GeminiSparkleView(size: 16)
                                Text("角色库").font(.system(size: 15, weight: .medium)).foregroundColor(.primary)
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
                            }
                            .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 46)
                            .background(Theme.inputFill).cornerRadius(16).contentShape(Rectangle())
                        }.buttonStyle(PlainButtonStyle())
                            .accessibilityIdentifier("character-library")
                    }
                    HStack {
                        Text("最近对话").font(.caption).fontWeight(.semibold).foregroundColor(.secondary)
                        Spacer()
                        exportMenu
                    }.padding(.top, 6).padding(.horizontal, 4)
                    ForEach(rows) { result in
                        let c = result.conversation
                        let selected = c.id == store.selectedID
                        Button { store.selectConversation(c.id, scrollTo: result.messageID); close() } label: {
                            HStack(alignment: .center, spacing: 10) {
                                Image(systemName: selected ? "bubble.left.fill" : "bubble.left")
                                    .font(.system(size: 13))
                                    .foregroundColor(selected ? Theme.accent : .secondary)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(c.title).font(.system(size: 15, weight: selected ? .semibold : .regular))
                                        .foregroundColor(.primary).lineLimit(1)
                                    preview(result).font(.caption).foregroundColor(.secondary).lineLimit(result.snippet == nil ? 1 : 2)
                                }
                                Spacer(minLength: 4)
                                Text(c.updatedAt, style: .date).font(.caption2).foregroundColor(.secondary)
                            }
                            .padding(.horizontal, 14).padding(.vertical, 12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(selected ? Theme.selectedPill : Theme.background.opacity(0.65))
                            .cornerRadius(16)
                            .contentShape(Rectangle())
                        }.buttonStyle(PlainButtonStyle()).contextMenu {
                            Button { title = c.title; sheet = .rename(c) } label: { Label("重命名", systemImage: "pencil") }
                            Button { export(c, json: true) } label: { Label("导出 JSON", systemImage: "square.and.arrow.up") }
                            Button { export(c, json: false) } label: { Label("导出 Markdown", systemImage: "doc.text") }
                            Button { deleting = c } label: { Label("删除", systemImage: "trash") }
                        }
                    }
                    if rows.isEmpty { Text("没有匹配的会话").foregroundColor(.secondary).padding(40) }
                    Text("长按会话可重命名、导出或删除").font(.caption).foregroundColor(.secondary).padding(.top, 6)
                    if let onSettings = onSettings {
                        Button(action: onSettings) {
                            HStack(spacing: 10) {
                                Image(systemName: "gearshape").foregroundColor(Theme.accent)
                                Text("应用设置").font(.system(size: 15, weight: .medium)).foregroundColor(.primary)
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
                            }
                            .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 46)
                            .background(Theme.inputFill).cornerRadius(16).contentShape(Rectangle())
                        }.buttonStyle(PlainButtonStyle())
                    }
                }.padding(16)
            }.background(Theme.drawerBackground.edgesIgnoringSafeArea(.all))
                .navigationTitle("对话空间").navigationBarTitleDisplayMode(.inline)
                .navigationBarItems(leading: HStack(spacing: 12) {
                    Button("完成") { close() }
                    Button("导入") { importing = true }
                        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
                            do {
                                let url = try result.get()
                                store.importArchive(from: url)
                            } catch { store.notice = error.localizedDescription }
                        }
                }, trailing: Button {
                    store.newConversation(); close()
                } label: { Image(systemName: "plus") })
        }.navigationViewStyle(StackNavigationViewStyle())
            .alert(item: $deleting) { c in
                Alert(title: Text("删除“\(c.title)”？"), message: Text("此操作无法撤销。"),
                    primaryButton: .destructive(Text("删除")) { store.deleteConversation(c.id) }, secondaryButton: .cancel(Text("取消")))
            }
            .sheet(item: $sheet) { destination in
                Group {
                    switch destination {
                    case .rename(let c): renameEditor(c)
                    case .share(let file): ShareSheet(url: file.url) { store.notice = "分享失败，请检查可用空间或换一个保存位置。" }
                    }
                }.applyAppAppearance(store.settings.appearance)
            }
    }
    private func close() { if let onSelect = onSelect { onSelect() } else { presentation.wrappedValue.dismiss() } }
    private func renameEditor(_ c: Conversation) -> some View {
        NavigationView {
            VStack(spacing: 20) {
                TextField("会话名称", text: $title).roundedInputStyle()
                Button("保存") { store.rename(c.id, title: title); sheet = nil }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Spacer()
            }.padding().background(Theme.background.edgesIgnoringSafeArea(.all))
                .navigationTitle("重命名").navigationBarTitleDisplayMode(.inline)
                .navigationBarItems(trailing: Button("取消") { sheet = nil })
        }.navigationViewStyle(StackNavigationViewStyle())
    }
    private func export(_ c: Conversation, json: Bool) {
        guard let latest = store.exportConversations().first(where: { $0.id == c.id }) else {
            store.notice = "该会话已不存在。"; return
        }
        prepare(json ? .backup([latest]) : .markdown(latest))
    }
    private func prepare(_ export: ShareFile.ChatExport) {
        guard !preparing else { return }
        preparing = true
        ShareFile.prepare(export) { result in
            preparing = false
            switch result {
            case .success(let file): sheet = .share(file)
            case .failure(let error): store.notice = "导出失败，" + error.localizedDescription
            }
        }
    }
}
