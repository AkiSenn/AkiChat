import Foundation

struct ConversationSearchResult: Identifiable {
    let conversation: Conversation
    let messageID: UUID?
    let snippet: Snippet?
    var id: UUID { conversation.id }

    struct Snippet {
        let before: String
        let match: String
        let after: String

        init(_ text: String, range: Range<String.Index>) {
            let left = text[..<range.lowerBound].suffix(8)
            let right = text[range.upperBound...].prefix(36)
            func inline(_ part: Substring) -> String {
                String(part).components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
            }
            before = (left.startIndex == text.startIndex ? "" : "…") + inline(left) + (left.last?.isWhitespace == true ? " " : "")
            match = String(text[range].prefix(48))
            after = (right.first?.isWhitespace == true ? " " : "") + inline(right) + (right.endIndex == text.endIndex ? "" : "…")
        }
    }

    static func results(_ conversations: [Conversation], query: String, live: ChatPresentation? = nil) -> [Self] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return conversations.compactMap { conversation -> Self? in
            if !term.isEmpty {
                // Stream checkpoints can lag the timeline. Use visible row IDs for navigation.
                let messages: [Message]
                if let live = live, live.sessionID == conversation.id {
                    messages = live.rows.map(\.message)
                } else {
                    messages = conversation.messages
                }
                for message in messages.reversed() where message.role != .tool {
                    if let range = message.content.range(of: term, options: .caseInsensitive, locale: .current) {
                        return Self(conversation: conversation, messageID: message.id,
                                    snippet: Snippet(message.content, range: range))
                    }
                }
                guard conversation.title.localizedCaseInsensitiveContains(term) else { return nil }
            }
            return Self(conversation: conversation, messageID: nil, snippet: nil)
        }.sorted { $0.conversation.updatedAt > $1.conversation.updatedAt }
    }
}
