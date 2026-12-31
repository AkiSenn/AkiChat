import SwiftUI
import UIKit

extension Message {
    var copyableText: String? {
        let text = content.isEmpty ? reasoning : content
        return text.allSatisfy(\.isWhitespace) ? nil : text
    }
}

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
                .padding(.horizontal, 16).padding(.vertical, 11)
                .background(Theme.userBubble)
                .cornerRadius(22)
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
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                if let identity = character { CharacterAvatar(identity: identity).frame(width: 26, height: 26) }
                else { GeminiSparkleView(size: 19, animated: isActive) }
                Text(character?.name ?? "AkiChat").font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundColor(.primary.opacity(0.85))
                if message.id == greetingID {
                    Text("开场白 · 本地").font(.caption2).foregroundColor(.secondary)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Theme.card).clipShape(Capsule())
                }
                Spacer()
            }
            if !message.reasoning.isEmpty || (isActive && message.content.isEmpty && thinkingExpected) {
                VStack(alignment: .leading, spacing: 10) {
                    Button { withAnimation(.easeOut(duration: 0.18)) { expanded.toggle() } } label: {
                        HStack(spacing: 8) {
                            GeminiSparkleView(size: 13, animated: isActive && message.content.isEmpty)
                            Text(isActive && message.content.isEmpty ? "正在思考…" : (expanded ? "隐藏思考过程" : "显示思考过程"))
                                .font(.system(size: 13, weight: .medium))
                            Spacer()
                            Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.system(size: 11, weight: .semibold))
                        }.foregroundColor(.primary.opacity(0.75))
                    }
                    if expanded && !message.reasoning.isEmpty {
                        HStack(alignment: .top, spacing: 10) {
                            RoundedRectangle(cornerRadius: 2).fill(Theme.geminiGradient).frame(width: 2.5)
                            ThrottledReasoningText(text: message.reasoning, size: max(12, fontSize - 2), color: .secondaryLabel, active: isActive)
                        }
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 11)
                .background(Theme.card)
                .cornerRadius(16)
            } else if isActive && message.content.isEmpty {
                HStack(spacing: 6) {
                    ProgressView().scaleEffect(0.7)
                    Text("正在生成…").font(.system(size: 13, weight: .medium)).foregroundColor(.secondary)
                }
            }
            ForEach(message.images) { attachment in
                AttachmentThumbnail(attachment: attachment).frame(maxHeight: 220).cornerRadius(16)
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
                    .padding(12).background(Theme.card).cornerRadius(16)
            }
            if let sources = message.sources, !sources.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Label("参考来源", systemImage: "globe").font(.caption).foregroundColor(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(sources.enumerated()), id: \.element.id) { item in
                                if let url = ToolPolicy.publicURL(item.element.url) {
                                    Link(destination: url) {
                                        HStack(spacing: 6) {
                                            Text("\(item.offset + 1)")
                                                .font(.system(size: 10, weight: .bold))
                                                .foregroundColor(Theme.accent)
                                                .frame(width: 18, height: 18)
                                                .background(Theme.selectedPill)
                                                .clipShape(Circle())
                                            Text(item.element.title)
                                                .font(.caption)
                                                .foregroundColor(.primary)
                                                .lineLimit(1)
                                        }
                                        .padding(.horizontal, 10).padding(.vertical, 8)
                                        .frame(maxWidth: 210, alignment: .leading)
                                        .background(Theme.card)
                                        .clipShape(Capsule())
                                    }
                                }
                            }
                        }
                    }
                }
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
    @ViewBuilder private var copyButton: some View {
        if let text = message.copyableText {
            Button {
                UIPasteboard.general.string = text
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .padding(.horizontal, 6).padding(.vertical, 4).contentShape(Rectangle())
            }.accessibilityLabel("复制消息")
        }
    }
}

private struct ThrottledReasoningText: View {
    let text: String
    let size: Double
    var color: UIColor = .secondaryLabel
    let active: Bool
    @State private var displayed = ""
    @State private var lastUpdate = Date.distantPast
    var body: some View {
        NativeRichText(text: displayed, size: size, color: color)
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
