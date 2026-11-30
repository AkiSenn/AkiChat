import SwiftUI
import UIKit

struct ChatComposer: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var draft: ComposerState
    var onPhotos: () -> Void
    var onAdvanced: () -> Void
    var onThinking: () -> Void
    var onSearch: () -> Void
    @State private var inputHeight: CGFloat = 42
    private var canSend: Bool {
        !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draft.images.isEmpty
    }
    private var placeholderText: String {
        if let name = store.current?.character?.snapshot.fields.name { return "和 \(name) 说点什么…" }
        return "向 \(store.providerName) 提问…"
    }
    var body: some View {
        VStack(spacing: 6) {
            if store.isGenerating && !store.generationStatus.isEmpty {
                statusBar
            }
            VStack(alignment: .leading, spacing: 6) {
                if !draft.images.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(draft.images) { attachment in
                                ZStack(alignment: .topTrailing) {
                                    AttachmentThumbnail(attachment: attachment, maxPixel: 160).frame(width: 60, height: 60).clipped().cornerRadius(10)
                                    Button { store.removeImage(attachment.id) } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.system(size: 18))
                                            .foregroundColor(.white).background(Color.black.opacity(0.6)).clipShape(Circle())
                                            .frame(width: 30, height: 30).contentShape(Rectangle())
                                    }.accessibilityLabel("移除图片")
                                }
                            }
                        }
                    }
                }
                HStack(alignment: .bottom, spacing: 8) {
                    ZStack(alignment: .topLeading) {
                        if draft.text.isEmpty {
                            Text(placeholderText)
                                .font(.system(size: 16))
                                .foregroundColor(Color(UIColor.placeholderText))
                                .padding(.top, 9).padding(.leading, 4)
                                .allowsHitTesting(false)
                        }
                        GrowingTextView(text: Binding(get: { draft.text }, set: { store.setDraft($0) }), height: $inputHeight)
                            .frame(height: inputHeight)
                            .accessibilityLabel("消息输入框")
                    }
                    Button {
                        if store.isGenerating { store.stop() } else { store.send() }
                    } label: {
                        Image(systemName: store.isGenerating ? "stop.fill" : "arrow.up")
                            .font(.system(size: store.isGenerating ? 14 : 16, weight: .bold))
                            .foregroundColor((store.isGenerating || canSend) ? .white : Color(UIColor.tertiaryLabel))
                            .frame(width: 36, height: 36)
                            .background(store.isGenerating ? Color(UIColor.systemRed) : (canSend ? Theme.accent : Color(UIColor.tertiarySystemFill)))
                            .clipShape(Circle())
                            .frame(width: 40, height: 40).contentShape(Rectangle())
                    }.accessibilityLabel(store.isGenerating ? "停止生成" : "发送")
                    .disabled(!store.isGenerating && !canSend)
                }
                HStack(spacing: 4) {
                    Button { onPhotos() } label: {
                        Image(systemName: "photo")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundColor(store.provider?.supportsVision == true && !store.isGenerating && draft.images.count < 4 ? Theme.accent : Color.secondary.opacity(0.45))
                            .frame(width: 40, height: 36).contentShape(Rectangle())
                    }
                    .frame(minHeight: 40)
                    .disabled(store.isGenerating || store.provider?.supportsVision != true || draft.images.count >= 4)
                    .accessibilityLabel("从相册添加图片")
                    .accessibilityHint(store.provider?.supportsVision == true ? (draft.images.count >= 4 ? "已达到最多四张图片上限" : "最多四张") : "当前模型不支持图片，请切换模型")
                    featureButton(thinkingLabel, symbol: "sparkles", active: thinkingActive, id: "thinking-button", action: onThinking)
                    featureButton(store.current?.options.searchMode == .always ? "每次搜索" : "联网", symbol: "globe", active: searchActive, id: "search-button", action: onSearch)
                    Spacer(minLength: 4)
                    Button { onAdvanced() } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundColor(Theme.accent)
                            .frame(width: 40, height: 36).contentShape(Rectangle())
                    }.frame(minHeight: 40).accessibilityLabel("会话控制台")
                }
            }.padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 6)
                .background(BlurView()).cornerRadius(22)
                .overlay(RoundedRectangle(cornerRadius: 22).stroke(Theme.hairline, lineWidth: 0.75))
                .padding(.horizontal, 12).padding(.bottom, 6)
        }
    }
    private var statusBar: some View {
        HStack(spacing: 8) {
            ProgressView().scaleEffect(0.7)
            Text(store.generationStatus).font(.caption).foregroundColor(.secondary).lineLimit(1)
            Spacer(minLength: 8)
            Button("停止") { store.stop() }.font(.caption).foregroundColor(Color(UIColor.systemRed))
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .background(Theme.card).cornerRadius(14)
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.hairline, lineWidth: 0.5))
        .padding(.horizontal, 16)
        .transition(.opacity)
    }
    private func featureButton(_ title: String, symbol: String, active: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 10).padding(.vertical, 7)
                .foregroundColor(active ? Theme.accent : .secondary)
                .background(active ? Theme.accent.opacity(0.14) : Color.primary.opacity(0.04))
                .cornerRadius(14)
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(active ? Theme.accent.opacity(0.28) : Theme.hairline, lineWidth: 0.5))
        }.frame(minHeight: 40).accessibilityIdentifier(id).accessibilityValue(active ? "已开启" : "已关闭")
    }
    private var thinkingActive: Bool { ThinkingPolicy.active(store.provider, store.current) }
    private var searchActive: Bool {
        let mode = store.current?.options.searchMode ?? .off
        return mode != .off && store.searchConsent && store.searchCredentialAvailable && (mode != .automatic || store.provider?.options.supportsTools == true)
    }
    private var thinkingLabel: String {
        guard thinkingActive, let p = store.provider, let c = store.current else { return "深度思考" }
        return "思考 · " + (ThinkingPolicy.effort(p, c) ?? "默认")
    }
}
