import XCTest
import Combine
import SwiftUI
@testable import AkiChat

final class PerformanceRegressionTests: XCTestCase {
    private func history(_ count: Int) -> [Message] {
        (0..<count).map { Message(role: $0.isMultiple(of: 2) ? .user : .assistant, content: "消息 \($0) · **Markdown**\n\n```swift\nlet value = \($0)\n```", state: .complete) }
    }
    func testLongHistoryRowsKeepIdentityDuringStreaming() {
        for count in [100, 500, 1000] {
            let presentation = ChatPresentation()
            var messages = history(count)
            messages.append(Message(role: .assistant, content: "", state: .generating))
            presentation.select(UUID(), messages: messages)
            let original = presentation.rows
            var historyChanges = 0, activeChanges = 0, listChanges = 0
            let subscriptions = original.dropLast().map { $0.objectWillChange.sink { historyChanges += 1 } }
            let active = original.last!.objectWillChange.sink { activeChanges += 1 }
            let list = presentation.objectWillChange.sink { listChanges += 1 }
            for i in 1...100 { messages[messages.count - 1].content += "\(i) "; presentation.receive(messages) }
            XCTAssertEqual(historyChanges, 0); XCTAssertEqual(listChanges, 0); XCTAssertEqual(activeChanges, 100)
            XCTAssertTrue(zip(original, presentation.rows).allSatisfy { $0 === $1 })
            withExtendedLifetime((subscriptions, active, list)) {}
        }
    }
    func testLateImageReturnsToOriginalDraftAcrossRestart() throws {
        let db = try LocalDatabase(inMemory: true)
        let store = AppStore(database: db)
        let owner = try XCTUnwrap(store.selectedID)
        store.setDraft("原文")
        store.newConversation()
        store.setDraft("另一段")
        let other = try XCTUnwrap(store.selectedID)
        let image = Attachment(jpeg: Data([1, 2]), width: 100, height: 100)
        store.addImage(image, to: owner)
        XCTAssertTrue(store.draftImages.isEmpty)
        XCTAssertEqual(store.draft, "另一段")
        let done = expectation(description: "persist drafts")
        store.flushPersistence { done.fulfill() }
        wait(for: [done], timeout: 3)
        let restored = AppStore(database: db)
        restored.selectConversation(owner)
        XCTAssertEqual(restored.draftImages, [image])
        XCTAssertEqual(restored.draft, "原文")
        restored.selectConversation(other)
        XCTAssertTrue(restored.draftImages.isEmpty)
        XCTAssertEqual(restored.draft, "另一段")
        restored.deleteConversation(owner)
        restored.addImage(image, to: owner)
        XCTAssertTrue(restored.draftImages.isEmpty)
    }
    func testTypingDoesNotPublishWholeHistoryAndBackgroundSavesDraft() throws {
        let db = try LocalDatabase(inMemory: true)
        let c = Conversation(providerID: Provider.deepSeek.id, messages: history(500))
        try db.save([c], key: "conversations.v1")
        let store = AppStore(database: db)
        var wholeStoreChanges = 0
        let sink = store.objectWillChange.sink { wholeStoreChanges += 1 }
        for i in 0..<100 { store.setDraft("draft \(i)") }
        XCTAssertEqual(wholeStoreChanges, 0); XCTAssertEqual(store.draft, "draft 99")
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        let saved = expectation(for: NSPredicate { _, _ in
            (try? db.load("conversations.v1", as: [Conversation].self))?.first?.draft == "draft 99"
        }, evaluatedWith: nil)
        wait(for: [saved], timeout: 3)
        let reloaded = AppStore(database: db)
        XCTAssertEqual(reloaded.draft, "draft 99"); XCTAssertEqual(reloaded.messages, c.messages)
        withExtendedLifetime(sink) {}
    }
    func testDraftSurvivesSessionChangeAndDeletingAnotherSession() throws {
        let store = AppStore(database: try LocalDatabase(inMemory: true))
        let first = try XCTUnwrap(store.selectedID)
        store.setDraft("first draft"); store.newConversation()
        let second = try XCTUnwrap(store.selectedID)
        store.setDraft("second draft"); store.selectConversation(first)
        XCTAssertEqual(store.draft, "first draft")
        store.setDraft("latest first draft"); store.deleteConversation(second)
        XCTAssertEqual(store.draft, "latest first draft")
        XCTAssertEqual(store.exportConversations().first?.draft, "latest first draft")
    }
    func testRestartRestoresLastSelectionWithoutReorderingHistory() throws {
        let db = try LocalDatabase(inMemory: true)
        let p = Provider.deepSeek
        try db.save([p], key: "providers.v1")
        var older = Conversation(title: "Older", providerID: p.id, messages: history(500))
        older.updatedAt = Date(timeIntervalSince1970: 100)
        older.options.modelID = p.modelID
        var newer = Conversation(title: "Newer", providerID: p.id)
        newer.updatedAt = Date(timeIntervalSince1970: 200)
        newer.draft = "other draft"
        try db.save([newer, older], key: "conversations.v1")
        let store = AppStore(database: db)
        XCTAssertEqual(store.selectedID, newer.id)
        store.selectConversation(older.id)
        store.setDraft("unfinished")
        let image = Attachment(jpeg: Data([1, 2]), width: 1, height: 1)
        store.addImage(image, to: older.id)
        store.selectConversation(newer.id)
        store.selectConversation(older.id)
        let done = expectation(description: "serial writes drained")
        store.flushPersistence { done.fulfill() }
        wait(for: [done], timeout: 3)

        let restored = AppStore(database: db)
        XCTAssertEqual(restored.selectedID, older.id)
        XCTAssertEqual(restored.draft, "unfinished")
        XCTAssertEqual(restored.draftImages, [image])
        XCTAssertEqual(restored.current?.options.modelID, p.modelID)
        XCTAssertEqual(restored.current?.updatedAt, older.updatedAt)
        XCTAssertEqual(restored.messages.count, 500)
        restored.deleteConversation(older.id)
        let deleted = expectation(description: "replacement selection saved")
        restored.flushPersistence { deleted.fulfill() }
        wait(for: [deleted], timeout: 3)
        XCTAssertEqual(try db.load("selectedConversation.v1", as: UUID.self), newer.id)
        try db.save(older.id, key: "selectedConversation.v1")
        let recovered = AppStore(database: db)
        XCTAssertEqual(recovered.selectedID, newer.id)
        XCTAssertEqual(recovered.draft, "other draft")
        XCTAssertTrue(recovered.draftImages.isEmpty)
    }
    func testStreamCheckpointsAndCancellationPreserveLatestContent() throws {
        let db = try LocalDatabase(inMemory: true)
        var p = Provider.deepSeek; p.apiKeyReference = UUID().uuidString
        try KeychainStore.write("mock", reference: p.apiKeyReference)
        defer { try? KeychainStore.delete(p.apiKeyReference) }
        try db.save([p], key: "providers.v1")
        try db.save([Conversation(providerID: p.id, messages: history(100))], key: "conversations.v1")
        let sender = PerformanceSender()
        let store = AppStore(database: db, senderFactory: { sender })
        store.setDraft("go"); store.send()
        XCTAssertTrue(store.isGenerating)
        var storeChanges = 0
        let sink = store.objectWillChange.sink { storeChanges += 1 }
        for i in 0..<100 { sender.update?(ChatSnapshot(content: "last \(i)")) }
        XCTAssertLessThan(storeChanges, 20)
        XCTAssertEqual(store.chat.rows.last?.message.content, "last 99")
        let exported = try XCTUnwrap(store.exportConversations().first)
        XCTAssertEqual(exported.messages.last?.content, "last 99")
        XCTAssertTrue(ExportService.markdown(exported).contains("生成中（部分内容）"))
        XCTAssertTrue(store.isGenerating)
        store.stop()
        XCTAssertEqual(store.messages.last?.content, "last 99"); XCTAssertEqual(store.messages.last?.state, .stopped)
        XCTAssertEqual(store.messages.count, 102)
        let saved = expectation(for: NSPredicate { _, _ in
            (try? db.load("conversations.v1", as: [Conversation].self))?.first?.messages.last?.content == "last 99"
        }, evaluatedWith: nil)
        wait(for: [saved], timeout: 3); withExtendedLifetime(sink) {}
    }
    func testForkSavesOriginalDraftAndIndependentHistory() throws {
        let db = try LocalDatabase(inMemory: true)
        let p = Provider.deepSeek
        try db.save([p], key: "providers.v1")
        var source = Conversation(providerID: p.id, messages: history(4))
        source.options.modelID = p.modelID
        let version = SummaryVersion(text: "prior", coveredMessageIDs: [source.messages[0].id, source.messages[1].id],
                                     providerID: p.id, modelID: p.modelID)
        source.summaries = [version]; source.activeSummaryID = version.id
        try db.save([source], key: "conversations.v1")
        let store = AppStore(database: db)
        let image = Attachment(jpeg: Data([1, 2]), width: 1, height: 1)
        store.setDraft("original draft")
        store.addImage(image, to: source.id)
        let target = source.messages[2].id
        store.forkConversation(source.id, through: target)
        let fork = try XCTUnwrap(store.current)
        XCTAssertNotEqual(fork.id, source.id)
        XCTAssertEqual(store.messages.map(\.content), source.messages.prefix(3).map(\.content))
        XCTAssertTrue(Set(fork.messages.map(\.id)).isDisjoint(with: source.messages.map(\.id)))
        XCTAssertEqual(fork.activeSummary?.coveredMessageIDs, fork.messages.prefix(2).map(\.id))
        XCTAssertTrue(store.draft.isEmpty && store.draftImages.isEmpty)
        XCTAssertEqual(store.provider?.modelID, p.modelID)
        store.forkConversation(source.id, through: target)
        XCTAssertEqual(store.conversations.count, 2)
        store.setDraft("branch draft")
        store.selectConversation(source.id)
        XCTAssertEqual(store.draft, "original draft")
        XCTAssertEqual(store.draftImages, [image])
        XCTAssertEqual(store.messages, source.messages)
        let done = expectation(description: "persist both conversations")
        store.flushPersistence { done.fulfill() }
        wait(for: [done], timeout: 3)
        let restored = AppStore(database: db)
        restored.selectConversation(fork.id)
        XCTAssertEqual(restored.messages, fork.messages)
        XCTAssertEqual(restored.draft, "branch draft")
        restored.clearCurrent()
        restored.selectConversation(source.id)
        XCTAssertEqual(restored.messages, source.messages)
        XCTAssertEqual(restored.draftImages, [image])
    }

    func testHistorySearchUsesLiveRowsOnlyForTheirOwnSession() throws {
        let old = Message(role: .assistant, content: "old checkpoint")
        let active = Conversation(title: "Current", providerID: Provider.deepSeek.id, messages: [old])
        let other = Conversation(title: "Other", providerID: active.providerID, messages: [old])
        let live = ChatPresentation()
        live.select(active.id, messages: [old])
        let replacement = Message(role: .assistant, content: "new visible text", state: .generating)
        live.receive([replacement])
        let chats = [active, other]
        let hits = ConversationSearchResult.results(chats, query: "visible", live: live)
        XCTAssertEqual(hits.map(\.id), [active.id])
        XCTAssertEqual(hits.first?.messageID, replacement.id)
        XCTAssertEqual(ConversationSearchResult.results(chats, query: "checkpoint", live: live).map(\.id), [other.id])
        XCTAssertEqual(ConversationSearchResult.results(chats, query: "", live: live).count, 2)
        XCTAssertEqual(active.messages, [old])
    }

    func testFirstSendPreservesRenamedDraftFoundThroughHistorySearch() throws {
        let db = try LocalDatabase(inMemory: true)
        var p = Provider.deepSeek
        p.apiKeyReference = UUID().uuidString
        try KeychainStore.write("mock", reference: p.apiKeyReference)
        defer { try? KeychainStore.delete(p.apiKeyReference) }
        try db.save([p], key: "providers.v1")
        let sender = PerformanceSender()
        let store = AppStore(database: db, senderFactory: { sender })
        let owner = try XCTUnwrap(store.selectedID)
        store.rename(owner, title: "  极光计划  ")
        store.setDraft("周五出发")
        store.newConversation()
        let other = try XCTUnwrap(store.selectedID)
        store.setDraft("其他草稿")
        let result = try XCTUnwrap(ConversationSearchResult.results(store.conversations, query: "极光").first)
        XCTAssertEqual(result.id, owner)
        XCTAssertNil(result.messageID)
        store.selectConversation(result.id, scrollTo: result.messageID)
        XCTAssertEqual(store.draft, "周五出发")
        store.send()
        XCTAssertEqual(store.messages.first?.content, "周五出发")
        sender.update?(ChatSnapshot(content: "收到"))
        store.stop()
        XCTAssertEqual(store.current?.title, "极光计划")
        XCTAssertEqual(ConversationSearchResult.results(store.conversations, query: "极光").map { $0.id }, [owner])

        store.selectConversation(other)
        XCTAssertEqual(store.draft, "其他草稿")
        store.send()
        XCTAssertEqual(store.current?.title, "其他草稿")
        store.stop()
    }
    func testHistorySearchPrefersNewestVisibleMatchAndPreservesOrdering() throws {
        let messages = [Message(role: .user, content: "older aurora"),
                        Message(role: .assistant, content: String(repeating: "🌌", count: 120) + "看 Aurora 夜空"),
                        Message(role: .tool, content: "secret aurora"),
                        Message(role: .user, content: "unrelated")]
        var history = Conversation(title: "history", providerID: Provider.deepSeek.id, messages: messages)
        history.updatedAt = .distantPast
        let title = Conversation(title: "Aurora notes", providerID: Provider.deepSeek.id)
        let rows = ConversationSearchResult.results([history, title], query: " aurora ")
        XCTAssertEqual(rows.map { $0.id }, [title.id, history.id])
        XCTAssertNil(rows.first?.messageID)
        let hit = try XCTUnwrap(rows.last)
        XCTAssertEqual(hit.messageID, messages[1].id)
        XCTAssertEqual(hit.snippet?.match, "Aurora")
        XCTAssertTrue(hit.snippet?.before.hasPrefix("…") == true)
        XCTAssertTrue(hit.snippet?.after.contains("夜空") == true)
        XCTAssertTrue(ConversationSearchResult.results([history], query: "secret").isEmpty)
        let all = ConversationSearchResult.results([history, title], query: "  ")
        XCTAssertEqual(all.map { $0.id }, [title.id, history.id])
        XCTAssertTrue(all.allSatisfy { $0.snippet == nil })
    }
    func testReselectKeepsStreamAndSwitchRejectsLateEvents() throws {
        let db = try LocalDatabase(inMemory: true)
        var p = Provider.deepSeek; p.apiKeyReference = UUID().uuidString
        try KeychainStore.write("mock", reference: p.apiKeyReference)
        defer { try? KeychainStore.delete(p.apiKeyReference) }
        try db.save([p], key: "providers.v1")
        let sender = PerformanceSender()
        let store = AppStore(database: db, senderFactory: { sender })
        let other = try XCTUnwrap(store.selectedID)
        store.setDraft("other draft"); store.newConversation()
        let active = try XCTUnwrap(store.selectedID)
        store.setDraft("question"); store.send()
        sender.update?(ChatSnapshot(content: "partial"))
        store.setDraft("next question")
        let hit = try XCTUnwrap(store.messages.first?.id)
        store.forkConversation(active, through: hit)
        XCTAssertEqual(store.selectedID, active)
        XCTAssertTrue(store.isGenerating); XCTAssertFalse(sender.cancelled)
        store.selectConversation(active, scrollTo: hit)
        XCTAssertEqual(store.chat.scrollTarget, hit)
        let request = store.chat.scrollRequest
        store.selectConversation(active, scrollTo: hit)
        XCTAssertGreaterThan(store.chat.scrollRequest, request)
        XCTAssertTrue(store.isGenerating); XCTAssertFalse(sender.cancelled)
        sender.update?(ChatSnapshot(content: "continued"))
        XCTAssertEqual(store.chat.rows.last?.message.content, "continued")
        let match = try XCTUnwrap(ConversationSearchResult.results(store.conversations, query: "continued", live: store.chat).first)
        XCTAssertEqual(match.id, active)
        XCTAssertEqual(match.messageID, store.chat.rows.last?.id)
        store.selectConversation(match.id, scrollTo: match.messageID)
        XCTAssertEqual(store.chat.scrollTarget, match.messageID)
        XCTAssertEqual(store.draft, "next question")
        XCTAssertTrue(store.isGenerating)
        XCTAssertFalse(sender.cancelled)
        store.selectConversation(other)
        XCTAssertNil(store.chat.scrollTarget)
        XCTAssertTrue(sender.cancelled); XCTAssertFalse(store.isGenerating)
        sender.update?(ChatSnapshot(content: "late"))
        sender.finish?(.success(ChatSnapshot(content: "late")))
        XCTAssertTrue(store.chat.rows.isEmpty); XCTAssertEqual(store.draft, "other draft")
        store.selectConversation(active)
        XCTAssertEqual(store.messages.last?.state, .stopped)
        XCTAssertEqual(store.messages.last?.content, "continued")
        XCTAssertEqual(store.draft, "next question")
    }
    func testEditOlderQuestionRequiresConfirmationAndKeepsDraft() throws {
        let db = try LocalDatabase(inMemory: true)
        var p = Provider.deepSeek; p.apiKeyReference = UUID().uuidString
        defer { try? KeychainStore.delete(p.apiKeyReference) }
        try db.save([p], key: "providers.v1")
        let original = history(1000)
        try db.save([Conversation(providerID: p.id, messages: original)], key: "conversations.v1")
        let sender = PerformanceSender()
        let store = AppStore(database: db, senderFactory: { sender })
        store.setDraft("unsent")
        let id = original[2].id
        XCTAssertFalse(store.retryWouldRemoveLaterTurns(original[998].id))
        var validationError: String?
        XCTAssertFalse(store.editAndResend(id, text: "edited", confirmedRemoval: true,
                                           onValidationError: { validationError = $0 }))
        XCTAssertNotNil(validationError)
        XCTAssertEqual(store.messages.count, 1000)
        try KeychainStore.write("mock", reference: p.apiKeyReference)
        XCTAssertFalse(store.editAndResend(id, text: "edited"))
        XCTAssertEqual(store.messages.map(\.id), original.map(\.id))
        XCTAssertEqual(store.messages[2].content, original[2].content)
        XCTAssertEqual(sender.requests, 0)
        XCTAssertTrue(store.editAndResend(id, text: "edited", confirmedRemoval: true))
        sender.finish?(.success(ChatSnapshot(content: "new reply")))
        XCTAssertEqual(store.messages.last?.content, "new reply")
        XCTAssertEqual(store.messages.count, 4)
        XCTAssertEqual(store.messages[2].content, "edited")
        XCTAssertEqual(store.draft, "unsent")
        XCTAssertEqual(sender.requests, 1)
        store.stop()
    }
    func testRetryAfterDisconnectAndOlderTurnConfirmation() throws {
        let db = try LocalDatabase(inMemory: true)
        var p = Provider.deepSeek; p.apiKeyReference = UUID().uuidString
        try KeychainStore.write("mock", reference: p.apiKeyReference)
        defer { try? KeychainStore.delete(p.apiKeyReference) }
        try db.save([p], key: "providers.v1")
        let original = history(2)
        try db.save([Conversation(providerID: p.id, messages: original)], key: "conversations.v1")
        let sender = PerformanceSender()
        let store = AppStore(database: db, senderFactory: { sender })
        store.setDraft("second question"); store.send()
        sender.update?(ChatSnapshot(content: "partial"))
        sender.finish?(.failure(URLError(.networkConnectionLost)))
        let failed = try XCTUnwrap(store.messages.last)
        XCTAssertEqual(failed.state, .failed); XCTAssertEqual(failed.content, "partial")
        XCTAssertTrue(failed.error?.contains("重新生成") == true)
        store.setDraft("unsent")
        store.regenerate(from: original[1].id)
        XCTAssertEqual(store.messages.count, 4); XCTAssertFalse(store.isGenerating)
        XCTAssertEqual(sender.requests, 1)
        store.regenerate(from: failed.id)
        XCTAssertEqual(sender.requests, 2)
        sender.finish?(.failure(URLError(.timedOut)))
        let timeout = try XCTUnwrap(store.messages.last)
        XCTAssertTrue(timeout.error?.contains("超时") == true)
        XCTAssertEqual(timeout.id, failed.id)
        XCTAssertEqual(timeout.content, "partial")
        XCTAssertEqual(store.chat.rows.last?.message.content, "partial")
        XCTAssertEqual(store.messages.filter { $0.content == "second question" }.count, 1)
        store.regenerate(from: timeout.id)
        sender.finish?(.success(ChatSnapshot(content: "recovered")))
        XCTAssertEqual(store.messages.last?.content, "recovered")
        XCTAssertEqual(store.messages.count, 4)
        store.regenerate(from: original[1].id, confirmedRemoval: true)
        XCTAssertEqual(sender.requests, 4)
        sender.finish?(.success(ChatSnapshot(content: "replacement")))
        XCTAssertEqual(store.messages.map(\.content), [original[0].content, "replacement"])
        XCTAssertEqual(store.draft, "unsent")
    }
    func testRetryAfterModelChangeKeepsStoppedAnswerUntilNewOutput() throws {
        let db = try LocalDatabase(inMemory: true)
        var p = Provider.deepSeek
        p.apiKeyReference = UUID().uuidString
        try KeychainStore.write("mock", reference: p.apiKeyReference)
        defer { try? KeychainStore.delete(p.apiKeyReference) }
        try db.save([p], key: "providers.v1")
        let models = [p.modelID, "deepseek-v4-pro"].map { ModelRecord(id: $0, name: $0) }
        try db.save([ModelCatalog(id: p.id, models: models)], key: "catalogs.v2")
        let sender = PerformanceSender()
        let store = AppStore(database: db, senderFactory: { sender })
        store.setDraft("question"); store.send()
        sender.update?(ChatSnapshot(content: "previous answer"))
        store.stop()
        let original = store.messages
        store.setDraft("next draft")
        store.selectModel(providerID: p.id, modelID: models[1].id)
        let id = try XCTUnwrap(original.last?.id)
        store.regenerate(from: id)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(sender.body)) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, models[1].id)
        let sent = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(sent.filter { $0["role"] as? String == "user" }.count, 1)
        XCTAssertFalse(sent.contains { $0["role"] as? String == "assistant" })
        sender.update?(ChatSnapshot())
        XCTAssertEqual(store.exportConversations().first?.messages, original)
        let saved = expectation(description: "retry checkpoint")
        store.flushPersistence { saved.fulfill() }
        wait(for: [saved], timeout: 3)
        XCTAssertEqual(try db.loadConversations()?.first?.messages.last?.content, "previous answer")
        store.stop()
        XCTAssertEqual(store.messages, original)
        XCTAssertEqual(store.chat.rows.last?.id, id)
        store.regenerate(from: id)
        sender.update?(ChatSnapshot(content: "new answer"))
        XCTAssertEqual(store.chat.rows.last?.message.content, "new answer")
        store.stop()
        XCTAssertEqual(store.messages.map(\.content), ["question", "new answer"])
        XCTAssertEqual(store.draft, "next draft")
        XCTAssertEqual(store.provider?.modelID, models[1].id)
    }
    func testReasoningOnlyRetryRestoresAnswerOnStopFailureAndSwitch() throws {
        let db = try LocalDatabase(inMemory: true)
        var p = Provider.deepSeek
        p.apiKeyReference = UUID().uuidString
        try KeychainStore.write("mock", reference: p.apiKeyReference)
        defer { try? KeychainStore.delete(p.apiKeyReference) }
        try db.save([p], key: "providers.v1")
        let sender = PerformanceSender()
        let store = AppStore(database: db, senderFactory: { sender })
        let other = try XCTUnwrap(store.selectedID)
        store.setDraft("other draft")
        store.newConversation()
        let owner = try XCTUnwrap(store.selectedID)
        store.setDraft("question")
        store.send()
        sender.finish?(.success(ChatSnapshot(content: "saved answer")))
        let original = store.messages
        let id = try XCTUnwrap(original.last?.id)
        let image = Attachment(jpeg: Data([1, 2]), width: 1, height: 1)
        store.setDraft("next draft")
        store.addImage(image, to: owner)
        let cases = [("stop", ""), ("failure", ""), ("switch", ""), ("length", ""),
                     ("stop", "\n"), ("failure", " \t"), ("switch", "\r\n"), ("blank", "　 ")]
        for (outcome, content) in cases {
            store.notice = nil
            store.regenerate(from: id)
            sender.update?(ChatSnapshot(content: content, reasoning: "preview"))
            XCTAssertEqual(store.chat.rows.last?.message.reasoning, "preview")
            XCTAssertEqual(store.exportConversations().first { $0.id == owner }?.messages, original)
            switch outcome {
            case "length", "blank":
                let reason = outcome == "length" ? "length" : "stop"
                sender.finish?(.success(ChatSnapshot(content: content, reasoning: "preview", finishReason: reason)))
                XCTAssertTrue(store.notice?.contains("已保留上次回答") == true)
                if outcome == "length" { XCTAssertTrue(store.notice?.contains("输出长度") == true) }
            case "failure":
                sender.finish?(.failure(URLError(.networkConnectionLost)))
            case "switch":
                store.selectConversation(other)
                sender.update?(ChatSnapshot(content: "late"))
                sender.finish?(.success(ChatSnapshot(content: "late")))
                XCTAssertTrue(store.messages.isEmpty)
                XCTAssertEqual(store.draft, "other draft")
                XCTAssertTrue(store.draftImages.isEmpty)
                store.selectConversation(owner)
            default:
                store.stop()
            }
            XCTAssertFalse(store.isGenerating)
            XCTAssertEqual(store.messages, original)
            XCTAssertEqual(store.chat.rows.last?.id, id)
            XCTAssertEqual(store.chat.rows.last?.message.content, "saved answer")
            XCTAssertEqual(store.draft, "next draft")
            XCTAssertEqual(store.draftImages, [image])
        }
        let saved = expectation(description: "preserve previous answer across retries")
        store.flushPersistence { saved.fulfill() }
        wait(for: [saved], timeout: 3)
        let persisted = try XCTUnwrap(try db.loadConversations()?.first { $0.id == owner })
        XCTAssertEqual(persisted.messages.last?.content, "saved answer")
        XCTAssertEqual(persisted.draft, "next draft")
        XCTAssertEqual(persisted.draftImages, [image])

        store.regenerate(from: id)
        sender.update?(ChatSnapshot(content: "\n", reasoning: "preview"))
        sender.update?(ChatSnapshot(content: "\n  replacement", reasoning: "preview"))
        store.stop()
        XCTAssertEqual(store.messages.last?.content, "\n  replacement")
        XCTAssertEqual(store.messages.last?.state, .stopped)
    }

    func testColdStreamCoalescesBeforeFirstRenderAndFinishesWithLatestText() {
        let document = MarkdownDocument()
        let done = expectation(description: "latest Markdown")
        let source = String(repeating: "中文 **段落**\n\n", count: 80)
        let final = source + "尾部 60"
        let expected = MarkdownParser.blocks(final)
        let sink = document.$blocks.dropFirst().sink { if $0 == expected { done.fulfill() } }
        // Synchronous burst on main: no background render can publish during the loop.
        for i in 1...60 { document.load(source + "尾部 \(i)", cacheResult: false, streaming: true) }
        print("CHAT_PERF coldBurst=60 submissionsBeforePublish=\(document.parseSubmissions)")
        XCTAssertEqual(document.parseSubmissions, 1)
        wait(for: [done], timeout: 5)
        XCTAssertEqual(document.parseSubmissions, 2)
        document.load(final)
        XCTAssertEqual(document.blocks, expected)
        withExtendedLifetime(sink) {}
    }
    func testSwitchBetweenImportedCopiesReplacesRowsWithSharedMessageIDs() {
        let presentation = ChatPresentation()
        var original = history(1000)
        presentation.select(UUID(), messages: original)
        weak var oldRow = presentation.rows.first
        original[0].content = "edited copy"
        presentation.select(UUID(), messages: original)
        XCTAssertNil(oldRow)
        XCTAssertEqual(presentation.rows.first?.message.content, "edited copy")
        original.append(Message(role: .tool, content: "hidden"))
        presentation.receive(original)
        XCTAssertEqual(presentation.rows.count, 1000)
    }
    func testMarkdownParsesOffMainAndDiscardsObsoleteResult() {
        let document = MarkdownDocument(parser: { source in
            XCTAssertFalse(Thread.isMainThread)
            return MarkdownParser.blocks(source)
        })
        let done = expectation(description: "latest document")
        let text = "new " + UUID().uuidString
        let sink = document.$blocks.dropFirst().sink { blocks in if blocks.first?.text == text { done.fulfill() } }
        document.load(String(repeating: "old\n\n", count: 20000), cacheResult: false)
        document.load(text, cacheResult: false)
        wait(for: [done], timeout: 3); XCTAssertEqual(document.blocks.first?.text, text)
        withExtendedLifetime(sink) {}
    }
    func testShortPullIntoHistoryStaysPausedUntilUserScrollsBack() {
        let scroll = UIScrollView(frame: CGRect(x: 0, y: 0, width: 414, height: 600))
        scroll.contentSize = CGSize(width: 414, height: 2300)
        scroll.contentOffset.y = 1700
        let follow = ScrollFollowController()
        follow.attach(scroll)
        defer { follow.detach() }
        follow.handlePan(.began)
        scroll.contentOffset.y = 1668
        follow.handlePan(.ended)
        XCTAssertFalse(follow.following)
        scroll.contentSize.height += 24
        let settled = expectation(description: "stream growth after a short drag")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { settled.fulfill() }
        wait(for: [settled], timeout: 1)
        XCTAssertEqual(scroll.contentOffset.y, 1668, accuracy: 1)

        // Same distance from the bottom, this time approaching it.
        follow.handlePan(.began)
        scroll.contentOffset.y = 1692
        follow.handlePan(.ended)
        XCTAssertTrue(follow.following)
        let returned = expectation(description: "resume at the latest row")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { returned.fulfill() }
        wait(for: [returned], timeout: 1)
        XCTAssertEqual(scroll.contentOffset.y, 1724, accuracy: 1)
    }

    func testScrollFollowUsesVisibleBottomAcrossKeyboardResize() {
        // The viewport gained 250 points as the keyboard closed. The last visible point stayed at 2300.
        XCTAssertTrue(ScrollFollowController.nearBottom(offset: 1460, content: 2324, viewport: 850,
                                                        bottomInset: 10, dragStartBottom: 2300))
        XCTAssertFalse(ScrollFollowController.nearBottom(offset: 1440, content: 2324, viewport: 850,
                                                         bottomInset: 10, dragStartBottom: 2300))
        XCTAssertTrue(ScrollFollowController.nearBottom(offset: 1694, content: 2300, viewport: 600,
                                                        bottomInset: 0, dragStartBottom: 2300))
    }

    func testScrollFollowingPausesDuringHistoryReading() {
        let scroll = UIScrollView(frame: CGRect(x: 0, y: 0, width: 414, height: 600))
        scroll.contentSize = CGSize(width: 414, height: 2000)
        let follow = ScrollFollowController(); follow.attach(scroll); follow.pause()
        scroll.contentOffset.y = 600; scroll.contentSize.height = 2300
        let paused = expectation(description: "paused after layout")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { paused.fulfill() }
        wait(for: [paused], timeout: 1); XCTAssertEqual(scroll.contentOffset.y, 600, accuracy: 1)
        follow.resume()
        let resumed = expectation(description: "following after request")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { resumed.fulfill() }
        wait(for: [resumed], timeout: 1)
        XCTAssertEqual(scroll.contentOffset.y, 1700, accuracy: 1); follow.detach()
        XCTAssertTrue(ScrollFollowController.nearBottom(offset: 1670, content: 2300, viewport: 600, bottomInset: 0))
        XCTAssertFalse(ScrollFollowController.nearBottom(offset: 600, content: 2300, viewport: 600, bottomInset: 0))
    }
    func testLegacyNamingKeepsProviderIdentityAndOtherModels() throws {
        var p = Provider.deepSeek; p.name = ProviderNaming.legacyFlashName; p.displayName = ProviderNaming.legacyFlashName
        let db = try LocalDatabase(inMemory: true); try db.save([p], key: "providers.v1")
        let store = AppStore(database: db)
        XCTAssertEqual(store.providerName, "DeepSeek"); XCTAssertEqual(store.selectedModelLabel, "deepseek-flash")
        XCTAssertEqual(store.providers[0].id, p.id); XCTAssertEqual(store.providers[0].apiKeyReference, p.apiKeyReference)
        let remote = try ModelDiscovery.parse(Data("{\"data\":[{\"id\":\"deepseek-flash\"},{\"id\":\"deepseek-v4-pro\"}]}".utf8), provider: p)
        XCTAssertTrue(remote[0].apply(to: p).supportsThinking)
        XCTAssertTrue(remote[0].apply(to: p).supportsVision)
        XCTAssertFalse(remote[1].apply(to: p).supportsThinking)
        let disabled = try ModelDiscovery.parse(Data("{\"data\":[{\"id\":\"deepseek-flash\",\"supports_reasoning\":false,\"supports_vision\":false,\"supports_tool_calls\":false}]}".utf8), provider: p)
        XCTAssertFalse(disabled[0].apply(to: p).supportsThinking)
        XCTAssertFalse(disabled[0].apply(to: p).supportsVision)
        XCTAssertFalse(disabled[0].apply(to: p).options.supportsTools)
        for model in remote { store.saveModel(model, providerID: p.id) }
        store.selectModel(providerID: p.id, modelID: "deepseek-v4-pro")
        let request = try RequestBuilder.make(provider: XCTUnwrap(store.provider), key: "mock", conversation: XCTUnwrap(store.current), settings: store.settings, stream: true)
        let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any]
        XCTAssertEqual(body?["model"] as? String, "deepseek-v4-pro")
        XCTAssertEqual(store.providerName, "DeepSeek"); XCTAssertEqual(store.selectedModelLabel, "deepseek-v4-pro")
        store.newConversation()
        XCTAssertEqual(store.providerName, "DeepSeek"); XCTAssertEqual(store.selectedModelLabel, "deepseek-v4-pro")
    }
    func testMeasureFiveHundredMessageStreamPresentation() {
        let base = history(500) + [Message(role: .assistant, content: "", state: .generating)]
        measure {
            let presentation = ChatPresentation(); var messages = base
            presentation.select(UUID(), messages: messages)
            for i in 0..<200 { messages[messages.count - 1].content = "tick \(i)"; presentation.receive(messages) }
        }
    }
    func testThumbnailDownsamplesAndReleasesOffscreenImage() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 400)).image { context in
            UIColor.blue.setFill(); context.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
        }
        let data = try XCTUnwrap(image.jpegData(compressionQuality: 0.7))
        let attachment = Attachment(jpeg: data, width: 600, height: 400)
        let loader = ThumbnailLoader()
        let loaded = expectation(description: "downsampled image")
        let sink = loader.$image.dropFirst().sink { image in if image != nil { loaded.fulfill() } }
        loader.load(attachment, maxPixel: 120)
        wait(for: [loaded], timeout: 3)
        XCTAssertLessThanOrEqual(loader.image?.cgImage?.width ?? 1000, 120)
        loader.release(); XCTAssertNil(loader.image)
        withExtendedLifetime(sink) {}
    }
    func testMessageCopySkipsEmptyRowsAndPreservesFormatting() {
        let image = Attachment(jpeg: Data([1]), width: 1, height: 1)
        XCTAssertNil(Message(role: .user, content: "", images: [image]).copyableText)
        XCTAssertNil(Message(role: .assistant, content: "", state: .failed, error: "offline").copyableText)
        XCTAssertNil(Message(role: .assistant, content: " \n\t", state: .stopped).copyableText)
        XCTAssertEqual(Message(role: .assistant, content: "", reasoning: "思考").copyableText, "思考")
        let code = "    print(1)\n"
        XCTAssertEqual(Message(role: .assistant, content: code, reasoning: "思考").copyableText, code)
    }

    func testCodeBlockDisplayMatchesLegacyCollapsedAndExpanded() {
        let values = [
            "",
            "single line",
            String(repeating: "line\n", count: 19),
            (0..<26).map { "line\($0)" }.joined(separator: "\n"),
            (0..<27).map { "line\($0)" }.joined(separator: "\n"),
            String(repeating: "文字 👩🏽‍💻\n\n", count: 20),
            String(repeating: "a\r\nb\r\n", count: 30),
            (0..<5000).map { "let line\($0) = \($0)" }.joined(separator: "\n") + "\n"
        ]
        for text in values {
            // Preserve prior Character-based split, including empty and trailing lines.
            let legacyLines = text.split(separator: "\n", omittingEmptySubsequences: false)
            for expanded in [false, true] {
                let display = CodeBlockDisplay(text: text, expanded: expanded)
                let long = legacyLines.count > 26
                let legacyText = long && !expanded ? legacyLines.prefix(20).joined(separator: "\n") : text
                XCTAssertEqual(display.lineCount, legacyLines.count)
                XCTAssertEqual(display.isLong, long)
                XCTAssertEqual(display.visibleText, legacyText)
            }
        }
    }

    func testMarkdownFenceBoundedIndentPreservesParsing() {
        for marker in ["```", "~~~"] {
            for indent in 0...3 {
                let spaces = String(repeating: " ", count: indent)
                let markdown = spaces + marker + "swift\n" + "let n = 1\n" + spaces + marker
                let blocks = MarkdownParser.blocks(markdown)
                XCTAssertEqual(blocks.map(\.kind), [.code("swift")])
                XCTAssertEqual(blocks.first?.text, "let n = 1")
            }
            let indented = "    " + marker + "swift\nplain\n    " + marker
            let blocks = MarkdownParser.blocks(indented)
            XCTAssertEqual(blocks.map(\.kind), [.paragraph])
            XCTAssertEqual(blocks.first?.text, indented)

            // Four-space pseudo-closer stays content until a valid closing fence.
            let pseudoClosing = "    " + marker
            let open = marker + "swift\n" + pseudoClosing + "\n" + marker
            let code = MarkdownParser.blocks(open)
            XCTAssertEqual(code.map(\.kind), [.code("swift")])
            XCTAssertEqual(code.first?.text, pseudoClosing)
        }
        let longLine = String(repeating: "文字 👩🏽‍💻 ", count: 10000)
        let normal = MarkdownParser.blocks(longLine)
        XCTAssertEqual(normal.map(\.kind), [.paragraph])
        XCTAssertEqual(normal.first?.text, longLine)
        let marker = "```"
        let fenced = MarkdownParser.blocks(marker + "\n" + longLine + "\n" + marker)
        XCTAssertEqual(fenced.map(\.kind), [.code("")])
        XCTAssertEqual(fenced.first?.text, longLine)
    }

    func testMeasureLongMarkdownParsing() {
        let source = "# Long document\n\n```swift\n" + (0..<5000).map { "let codeLine\($0) = \($0)" }.joined(separator: "\n") + "\n```"
        measure { XCTAssertEqual(MarkdownParser.blocks(source).count, 2) }
    }
}

private final class PerformanceSender: ChatRequestSending {
    var update: ((ChatSnapshot) -> Void)?
    var finish: ((Result<ChatSnapshot, Error>) -> Void)?
    var cancelled = false
    var requests = 0
    var body: Data?
    func send(_ request: URLRequest, wire: ChatWire, stream: Bool, onUpdate: @escaping (ChatSnapshot) -> Void, completion: @escaping (Result<ChatSnapshot, Error>) -> Void) { requests += 1; body = request.httpBody; update = onUpdate; finish = completion }
    func cancel() { cancelled = true }
}
