import Foundation
import Combine

final class MessageCell: ObservableObject, Identifiable {
    let id: UUID
    @Published private(set) var message: Message
    init(_ message: Message) { id = message.id; self.message = message }
    func update(_ value: Message) { if message != value { message = value } }
}

/// Stable row objects: token snapshots notify only the current row, not the session list.
final class ChatPresentation: ObservableObject {
    #if DEBUG
    private(set) var reconciliationCount = 0
    #endif
    @Published private(set) var rows: [MessageCell] = []
    @Published private(set) var sessionID: UUID?
    @Published private(set) var scrollRequest = 0
    private(set) var scrollTarget: UUID?
    private var cells: [UUID: MessageCell] = [:]
    private var messageCount = 0
    private var tailID: UUID?
    func select(_ id: UUID?, messages: [Message]) {
        if sessionID != id { cells = [:]; sessionID = id; requestLatest() }
        reconcile(messages)
    }
    func receive(_ messages: [Message]) {
        if messages.count == messageCount, let last = messages.last, last.id == tailID, let cell = cells[last.id] {
            cell.update(last)
        } else { reconcile(messages) }
    }
    func reconcile(_ messages: [Message]) {
        #if DEBUG
        reconciliationCount += 1
        #endif
        var next: [UUID: MessageCell] = [:]
        var visible: [MessageCell] = []
        next.reserveCapacity(messages.count)
        visible.reserveCapacity(messages.count)
        var changed = false
        for message in messages where message.role != .tool {
            let cell: MessageCell
            if let existing = cells[message.id] {
                existing.update(message)
                cell = existing
            } else {
                cell = MessageCell(message)
            }
            if !changed && (visible.count >= rows.count || rows[visible.count] !== cell) { changed = true }
            visible.append(cell)
            next[message.id] = cell
        }
        cells = next
        messageCount = messages.count
        tailID = messages.last?.id
        if changed || rows.count != visible.count { rows = visible }
    }
    func consumeScrollTarget() { scrollTarget = nil }
    func requestLatest() { scrollTarget = nil; scrollRequest += 1 }
    func requestMessage(_ id: UUID) {
        guard cells[id] != nil else { return }
        scrollTarget = id
        scrollRequest += 1
    }
}

/// Typing is deliberately independent from AppStore.objectWillChange.
final class ComposerState: ObservableObject {
    @Published var text = ""
    @Published var images: [Attachment] = []
    func load(_ conversation: Conversation?) {
        if text != (conversation?.draft ?? "") { text = conversation?.draft ?? "" }
        if images != (conversation?.draftImages ?? []) { images = conversation?.draftImages ?? [] }
    }
}

enum ProviderNaming {
    static let legacyFlashName = "DeepSeek V4.1 Flash 1017"
    static func normalize(_ value: Provider) -> Provider {
        var p = value
        if p.kind == .deepSeek {
            if p.name == legacyFlashName { p.name = "DeepSeek" }
            if p.displayName == legacyFlashName { p.displayName = p.modelID }
        }
        return p
    }
}
