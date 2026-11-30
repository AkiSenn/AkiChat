import SwiftUI
import UIKit

struct ChatComposer: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var draft: ComposerState
    var onPhotos: () -> Void
    var onAdvanced: () -> Void
    var onThinking: () -> Void
    var onSearch: () -> Void
    @State private var inputHeight: CGFloat = 42
    @State private var sendPulse = false
    private var canSend: Bool {
        !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draft.images.isEmpty
    }
    private var rainbowActive: Bool { store.isGenerating || sendPulse || canSend }
    private var rainbowFull: Bool { store.isGenerating || sendPulse }
    private var placeholderText: String {
        if let name = store.current?.character?.snapshot.fields.name { return "和 \(name) 聊聊…" }
        return "问问 \(store.providerName)…"
    }
    var body: some View {
        VStack(spacing: 8) {
            if store.isGenerating && !store.generationStatus.isEmpty {
                statusBar
            }
            VStack(alignment: .leading, spacing: 6) {
                if !draft.images.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(draft.images) { attachment in
                                ZStack(alignment: .topTrailing) {
                                    AttachmentThumbnail(attachment: attachment, maxPixel: 160).frame(width: 60, height: 60).clipped().cornerRadius(12)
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
                                .foregroundColor(.secondary.opacity(0.75))
                                .padding(.top, 9).padding(.leading, 4)
                                .allowsHitTesting(false)
                        }
                        GrowingTextView(text: Binding(get: { draft.text }, set: { store.setDraft($0) }), height: $inputHeight)
                            .frame(height: inputHeight)
                            .accessibilityLabel("消息输入框")
                    }
                    Button {
                        if store.isGenerating {
                            store.stop()
                        } else {
                            sendPulse = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { sendPulse = false }
                            store.send()
                        }
                    } label: {
                        ZStack {
                            if store.isGenerating {
                                Circle().fill(Color(UIColor.systemRed))
                            } else if canSend {
                                Circle().fill(Theme.geminiGradient)
                            } else {
                                Circle().fill(Theme.elevated)
                            }
                            Image(systemName: store.isGenerating ? "stop.fill" : "arrow.up")
                                .font(.system(size: store.isGenerating ? 13 : 16, weight: .bold))
                                .foregroundColor((store.isGenerating || canSend) ? .white : .secondary.opacity(0.55))
                        }
                        .frame(width: 36, height: 36)
                        .frame(width: 40, height: 40).contentShape(Rectangle())
                    }.accessibilityLabel(store.isGenerating ? "停止生成" : "发送")
                    .disabled(!store.isGenerating && !canSend)
                }
                HStack(spacing: 6) {
                    Button { onPhotos() } label: {
                        Image(systemName: "photo")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundColor(store.provider?.supportsVision == true && !store.isGenerating && draft.images.count < 4 ? .primary.opacity(0.8) : .secondary.opacity(0.4))
                            .frame(width: 36, height: 34)
                            .background(Theme.elevated.opacity(0.7))
                            .clipShape(Circle())
                            .frame(width: 40, height: 40).contentShape(Rectangle())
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
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(.primary.opacity(0.75))
                            .frame(width: 36, height: 34)
                            .background(Theme.elevated.opacity(0.7))
                            .clipShape(Circle())
                            .frame(width: 40, height: 40).contentShape(Rectangle())
                    }.frame(minHeight: 40).accessibilityLabel("会话控制台")
                }
            }
            .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 6)
            .background(
                ZStack {
                    if rainbowActive {
                        GeminiRainbowRing(cornerRadius: 28, lineWidth: rainbowFull ? 5.5 : 3.5, active: rainbowActive, duration: rainbowFull ? 2.6 : 4.2)
                            .blur(radius: rainbowFull ? 10 : 7)
                            .opacity(rainbowFull ? (colorScheme == .dark ? 0.56 : 0.36) : (colorScheme == .dark ? 0.28 : 0.18))
                            .allowsHitTesting(false)
                    }
                    RoundedRectangle(cornerRadius: 28).fill(Theme.card)
                }
            )
            .overlay(
                ZStack {
                    RoundedRectangle(cornerRadius: 28)
                        .stroke(Theme.hairline, lineWidth: 0.6)
                        .opacity(rainbowFull ? 0 : 1)
                    if rainbowActive {
                        GeminiRainbowRing(cornerRadius: 28, lineWidth: rainbowFull ? 1.85 : 1.15, active: rainbowActive, duration: rainbowFull ? 2.6 : 4.2)
                            .opacity(rainbowFull ? 0.95 : 0.55)
                            .allowsHitTesting(false)
                    }
                }
            )
            .animation(.easeInOut(duration: 0.28), value: rainbowActive)
            .animation(.easeInOut(duration: 0.28), value: rainbowFull)
            .padding(.horizontal, 12).padding(.bottom, 8)
        }
        .background(Theme.background)
    }
    private var statusBar: some View {
        HStack(spacing: 8) {
            GeminiSparkleView(size: 14, animated: true)
            Text(store.generationStatus).font(.caption).foregroundColor(.secondary).lineLimit(1)
            Spacer(minLength: 8)
            Button("停止") { store.stop() }
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(Color(UIColor.systemRed))
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
        .background(Theme.card).clipShape(Capsule())
        .padding(.horizontal, 16)
        .transition(.opacity)
    }
    private func featureButton(_ title: String, symbol: String, active: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 11).padding(.vertical, 7)
                .foregroundColor(active ? Theme.accent : .secondary)
                .background(active ? Theme.selectedPill : Theme.elevated.opacity(0.75))
                .clipShape(Capsule())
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
