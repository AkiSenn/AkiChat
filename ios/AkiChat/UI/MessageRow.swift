import SwiftUI
import UIKit

struct MessageRow: View, Equatable {
    let message: Message
    let fontSize: Double
    let isActive: Bool
    var isGenerating: Bool = false
    var onRetry: () -> Void
    var onEdit: () -> Void
    var character: CharacterIdentity? = nil
    var greetingID: UUID? = nil
    var thinkingExpected: Bool = false
    @State private var expanded = false
    @State private var toolsExpanded = false
    @State private var copied = false
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.message == rhs.message && lhs.fontSize == rhs.fontSize && lhs.isActive == rhs.isActive && lhs.isGenerating == rhs.isGenerating && lhs.character == rhs.character && lhs.greetingID == rhs.greetingID && lhs.thinkingExpected == rhs.thinkingExpected
    }
    var body: some View {
        Group {
            if message.role == .user { userLayout } else { assistantLayout }
        }
    }
    private var needsRichUserMarkdown: Bool {
        message.content.contains("```") || message.content.contains("~~~") || message.content.contains("\n|")
    }
    private var userLayout: some View {
        HStack {
            Spacer(minLength: 48)
            VStack(alignment: .trailing, spacing: 4) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(message.images) { attachment in
                        AttachmentThumbnail(attachment: attachment).frame(maxHeight: 220).cornerRadius(12)
                    }
                    if !message.content.isEmpty {
                        if needsRichUserMarkdown {
                            MarkdownView(source: message.content, size: fontSize)
                        } else {
                            Text(message.content)
                                .font(.system(size: CGFloat(fontSize)))
                                .foregroundColor(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Theme.userBubble)
                .cornerRadius(18)
                .overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.hairline, lineWidth: 0.5))
                if !isActive {
                    HStack(spacing: 12) {
                        copyButton
                        if !isGenerating {
                            Button(action: onEdit) {
                                Image(systemName: "pencil").padding(.horizontal, 6).padding(.vertical, 4).contentShape(Rectangle())
                            }.accessibilityLabel("编辑并重新发送")
                        }
                    }.font(.system(size: 12)).foregroundColor(.secondary).padding(.trailing, 4)
                }
            }
        }
    }
    private var assistantLayout: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                if let identity = character { CharacterAvatar(identity: identity).frame(width: 26, height: 26) }
                else { Image(systemName: "sparkles").font(.system(size: 13, weight: .semibold)).foregroundColor(Theme.accent) }
                Text(character?.name ?? "AKI").font(.system(size: 12, weight: .semibold, design: .rounded)).foregroundColor(.secondary)
                if message.id == greetingID {
                    Text("开场白 · 本地").font(.caption2).foregroundColor(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Theme.card).cornerRadius(6)
                }
                Spacer()
                if isActive { ProgressView().scaleEffect(0.7) }
            }
            if !message.reasoning.isEmpty || (isActive && message.content.isEmpty && thinkingExpected) {
                VStack(alignment: .leading, spacing: 8) {
                    Button { withAnimation(.easeOut(duration: 0.18)) { expanded.toggle() } } label: {
                        HStack {
                            Image(systemName: "sparkles").foregroundColor(Theme.accent)
                            Text(isActive && message.content.isEmpty ? "正在思考…" : "思考内容")
                            Spacer()
                            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        }.font(.system(size: 12, weight: .medium)).foregroundColor(.secondary)
                    }
                    if expanded && !message.reasoning.isEmpty {
                        ThrottledReasoningText(text: message.reasoning, size: max(12, fontSize - 2), active: isActive)
                    }
                }
                .padding(11).background(Theme.accent.opacity(0.08)).cornerRadius(12)
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.accent.opacity(0.16), lineWidth: 0.5))
            } else if isActive && message.content.isEmpty {
                Text("正在生成…").font(.system(size: 12, weight: .medium)).foregroundColor(.secondary)
            }
            ForEach(message.images) { attachment in
                AttachmentThumbnail(attachment: attachment).frame(maxHeight: 220).cornerRadius(12)
            }
            if !message.content.isEmpty {
                MarkdownView(source: message.content, size: fontSize, cacheResult: !isActive, streaming: isActive)
            }
            if let records = message.toolRecords, !records.isEmpty {
                DisclosureGroup(isExpanded: $toolsExpanded) {
                    ForEach(records) { record in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(record.call.function.name + (record.failed ? " · 失败" : " · 完成")).font(.caption).foregroundColor(record.failed ? .red : .secondary)
                            NativeRichText(text: record.call.function.arguments + "\n" + String(record.result.prefix(12000)), size: max(12, fontSize - 3))
                        }.padding(.vertical, 6)
                    }
                } label: { Text("工具记录 \(records.count) · 搜索 \(records.filter { $0.call.function.name == "web_search" }.count) 次（可能产生费用）").font(.caption) }
            }
            if let sources = message.sources, !sources.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("来源").font(.caption).foregroundColor(.secondary)
                    ForEach(Array(sources.enumerated()), id: \.element.id) { item in
                        if let url = ToolPolicy.publicURL(item.element.url) {
                            Link("[\(item.offset + 1)] " + item.element.title, destination: url).font(.footnote).frame(minHeight: 36, alignment: .leading)
                        }
                    }
                }.padding(10).background(Theme.card).cornerRadius(10)
            }
            if let error = message.error { Text(error).font(.caption).foregroundColor(.red) }
            if message.state == .stopped { Text("已停止 · 内容已保留").font(.caption).foregroundColor(.secondary) }
            if message.finishReason == "length" { Text("已达到最大输出长度，可在设置中提高上限。").font(.caption).foregroundColor(.secondary) }
            if let usage = message.usage {
                Text("输入 \(usage.prompt_tokens ?? 0) · 输出 \(usage.completion_tokens ?? 0) · 共 \(usage.total_tokens ?? 0) tokens")
                    .font(.system(size: 10, design: .monospaced)).foregroundColor(.secondary)
            }
            if !isActive {
                HStack(spacing: 14) {
                    copyButton
                    if message.id != greetingID && !isGenerating {
                        Button(action: onRetry) {
                            Label("重新生成", systemImage: "arrow.clockwise").padding(.horizontal, 6).padding(.vertical, 4).contentShape(Rectangle())
                        }.accessibilityLabel("重试回答")
                    }
                }.font(.system(size: 12)).foregroundColor(.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private var copyButton: some View {
        Button {
            UIPasteboard.general.string = message.content.isEmpty ? message.reasoning : message.content
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .padding(.horizontal, 6).padding(.vertical, 4).contentShape(Rectangle())
        }.accessibilityLabel("复制消息")
    }
}

private struct ThrottledReasoningText: View {
    let text: String
    let size: Double
    let active: Bool
    @State private var displayed = ""
    @State private var lastUpdate = Date.distantPast
    var body: some View {
        NativeRichText(text: displayed, size: size, color: .secondaryLabel)
            .onAppear { displayed = text; lastUpdate = Date() }
            .onChange(of: text) { next in
                if !active || Date().timeIntervalSince(lastUpdate) >= 0.30 {
                    displayed = next; lastUpdate = Date()
                }
            }
            .onChange(of: active) { isActive in
                if !isActive { displayed = text; lastUpdate = Date() }
            }
    }
}
