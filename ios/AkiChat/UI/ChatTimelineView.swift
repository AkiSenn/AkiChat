import SwiftUI

struct ChatTimelineView: View {
    @ObservedObject var presentation: ChatPresentation
    let fontSize: Double
    var onRetry: (UUID) -> Void
    var onEdit: (Message) -> Void
    let welcome: AnyView
    var character: CharacterIdentity? = nil
    var greetingID: UUID? = nil
    var thinkingExpected: Bool = false
    var isGenerating: Bool = false
    @StateObject private var follow = ScrollFollowController()
    var body: some View {
        ScrollViewReader { proxy in
            ZStack(alignment: .bottom) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        if presentation.rows.isEmpty { welcome }
                        ForEach(presentation.rows) { cell in
                            LiveMessageRow(cell: cell, fontSize: fontSize, isGenerating: isGenerating, onRetry: onRetry, onEdit: onEdit, character: character, greetingID: greetingID, thinkingExpected: thinkingExpected).id(cell.id)
                        }
                        Color.clear.frame(height: 8).id("latest")
                    }.padding(.horizontal, 16).padding(.vertical, 16).background(ScrollMetricsReader(controller: follow))
                }
                .onAppear { follow.resume(); DispatchQueue.main.async { proxy.scrollTo("latest", anchor: .bottom) } }
                .onChange(of: presentation.sessionID) { _ in follow.resume(); proxy.scrollTo("latest", anchor: .bottom) }
                .onChange(of: presentation.scrollRequest) { _ in follow.resume(); proxy.scrollTo("latest", anchor: .bottom) }
                if !follow.following && !presentation.rows.isEmpty {
                    Button {
                        follow.resume(); withAnimation(.easeOut(duration: 0.18)) { proxy.scrollTo("latest", anchor: .bottom) }
                    } label: {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(Theme.accent)
                            .frame(width: 38, height: 38)
                            .background(BlurView())
                            .clipShape(Circle())
                            .overlay(Circle().stroke(Color.primary.opacity(0.18), lineWidth: 0.75))
                            .shadow(color: Color.black.opacity(0.28), radius: 8, y: 3)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("返回最新消息")
                    .padding(.bottom, 8)
                }
            }
        }
    }
}

private struct LiveMessageRow: View {
    @ObservedObject var cell: MessageCell
    let fontSize: Double
    var isGenerating: Bool
    var onRetry: (UUID) -> Void
    var onEdit: (Message) -> Void
    var character: CharacterIdentity?
    var greetingID: UUID?
    var thinkingExpected: Bool
    var body: some View {
        MessageRow(message: cell.message, fontSize: fontSize, isActive: cell.message.state == .generating, isGenerating: isGenerating,
                   onRetry: { onRetry(cell.id) }, onEdit: { onEdit(cell.message) }, character: character, greetingID: greetingID, thinkingExpected: thinkingExpected).equatable()
    }
}
