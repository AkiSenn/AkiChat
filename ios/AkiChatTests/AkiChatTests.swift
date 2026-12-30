import XCTest
import SwiftUI
import UIKit
@testable import AkiChat

final class RequestTests: XCTestCase {
    func body(_ provider: Provider = .deepSeek, thinking: Bool = true, effort: ReasoningEffort = .high, stream: Bool = true) throws -> [String: Any] {
        var c = Conversation(providerID: provider.id); c.thinking = thinking; c.effort = effort
        c.messages = [Message(role: .user, content: "你好")]
        let request = try RequestBuilder.make(provider: provider, key: "mock-key", conversation: c, settings: AppSettings(), stream: stream)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer mock-key")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
    }
    func testDeepSeekDefaults() throws {
        XCTAssertEqual(Provider.deepSeek.modelID, "deepseek-flash")
        XCTAssertEqual(Provider.deepSeek.baseURL, "https://api.deepseek.com")
        XCTAssertEqual(try Endpoint.chatURL(Provider.deepSeek.baseURL).absoluteString, "https://api.deepseek.com/chat/completions")
        XCTAssertEqual(try body()["model"] as? String, "deepseek-flash")
    }
    func testEndpointNormalization() throws {
        for base in ["https://example.com/v1", "https://example.com/v1/", "https://example.com/v1/chat/completions", "https://example.com/v1/chat/completions/"] {
            XCTAssertEqual(try Endpoint.chatURL(base).absoluteString, "https://example.com/v1/chat/completions")
        }
        for invalid in ["http://example.com", "https://user:password@example.com", "https://example.com?key=x", "https://example.com/#x", "file:///tmp"] { XCTAssertThrowsError(try Endpoint.chatURL(invalid)) }
    }
    func testThinkingAndEffort() throws {
        for effort in ReasoningEffort.allCases {
            let value = try body(effort: effort)
            XCTAssertEqual((value["thinking"] as? [String: String])?["type"], "enabled")
            XCTAssertEqual(value["reasoning_effort"] as? String, effort == .medium ? "high" : effort.rawValue)
            XCTAssertNil(value["temperature"])
        }
        let off = try body(thinking: false)
        XCTAssertEqual((off["thinking"] as? [String: String])?["type"], "disabled")
        XCTAssertNil(off["reasoning_effort"])
        XCTAssertNotNil(off["temperature"])
    }
    func testOpenAIAdapterDoesNotLeakDeepSeekParameters() throws {
        var p = Provider.deepSeek; p.kind = .openAI
        p.requestsStreamingUsage = false
        let value = try body(p, stream: false)
        XCTAssertNil(value["thinking"]); XCTAssertNil(value["reasoning_effort"])
        XCTAssertEqual(value["stream"] as? Bool, false); XCTAssertNil(value["stream_options"])
        XCTAssertNil(try body(p)["stream_options"])
    }
    func testSystemContextAndNoHistoricalReasoning() throws {
        let p = Provider.deepSeek
        var c = Conversation(providerID: p.id)
        c.messages = [Message(role: .user, content: "one"), Message(role: .assistant, content: "answer", reasoning: "private-history"), Message(role: .user, content: "two")]
        let request = try RequestBuilder.make(provider: p, key: "mock", conversation: c, settings: AppSettings(), stream: true)
        let data = try XCTUnwrap(request.httpBody)
        let value = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let messages = try XCTUnwrap(value["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.count, 4)
        XCTAssertEqual(messages[0]["role"] as? String, "system")
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("private-history"))
        XCTAssertTrue(messages.allSatisfy { $0["reasoning_content"] == nil })
    }
    func testContextStartsAtUserAndExcludesFailedAssistant() {
        let m = [Message(role: .user, content: "1"), Message(role: .assistant, content: "2"), Message(role: .user, content: "3"), Message(role: .assistant, content: "bad", state: .failed), Message(role: .user, content: "4")]
        XCTAssertEqual(ContextBuilder.messages(m, limit: 3).map(\.content), ["3", "4"])
    }
    func testVisionBlocksAndCapabilityGuard() throws {
        var p = Provider.deepSeek
        var c = Conversation(providerID: p.id)
        c.messages = [Message(role: .user, content: "describe", images: [Attachment(jpeg: Data([1, 2]), width: 100, height: 100)])]
        let request = try RequestBuilder.make(provider: p, key: "mock", conversation: c, settings: AppSettings(), stream: false)
        let value = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        let messages = try XCTUnwrap(value["messages"] as? [[String: Any]])
        let blocks = try XCTUnwrap(messages.last?["content"] as? [[String: Any]])
        XCTAssertEqual(blocks[0]["type"] as? String, "text")
        XCTAssertEqual((blocks[1]["image_url"] as? [String: String])?["url"], "data:image/jpeg;base64,AQI=")
        p.supportsVision = false
        XCTAssertThrowsError(try RequestBuilder.make(provider: p, key: "mock", conversation: c, settings: AppSettings(), stream: false))
    }
    func testKeysAndHeadersValidation() {
        XCTAssertFalse(RequestBuilder.safeHeader("Authorization")); XCTAssertFalse(RequestBuilder.safeHeader("X-Api-Key"))
        XCTAssertFalse(RequestBuilder.safeHeader("X-Token")); XCTAssertFalse(RequestBuilder.safeHeader("A\r\nB"))
        XCTAssertTrue(RequestBuilder.safeHeader("X-Client-Version"))
        XCTAssertThrowsError(try RequestBuilder.make(provider: .deepSeek, key: "", conversation: Conversation(providerID: Provider.deepSeek.id), settings: AppSettings(), stream: true))
    }
}

final class SSETests: XCTestCase {
    func testEveryPossibleByteSplitIncludingUTF8() throws {
        let data = Data("data: {\"choices\":[{\"delta\":{\"content\":\"你好🌸\"}}]}\r\n\r\ndata: [DONE]\n\n".utf8)
        for split in 0...data.count {
            var parser = SSEParser()
            var events = try parser.feed(Data(data.prefix(split)))
            events += try parser.feed(Data(data.dropFirst(split)))
            XCTAssertEqual(events.count, 2)
            XCTAssertEqual(try ChatEnvelope.decode(Data(events[0].utf8)).choices?.first?.delta?.content, "你好🌸")
            XCTAssertEqual(events[1], "[DONE]")
            XCTAssertNoThrow(try parser.finish())
        }
    }
    func testByteAtATimeAndMultilineEvents() throws {
        var parser = SSEParser(), events: [String] = []
        for byte in Data("\u{feff}: ping\rdata: hello\rdata: world\r\rdata:[DONE]\n\n".utf8) { events += try parser.feed(Data([byte])) }
        XCTAssertEqual(events, ["hello\nworld", "[DONE]"])
    }
    func testUnfinishedEventAndInvalidUTF8() throws {
        var parser = SSEParser()
        XCTAssertEqual(try parser.feed(Data("data: {\"choices\":".utf8)), [])
        XCTAssertThrowsError(try parser.finish())
        var invalid = SSEParser()
        XCTAssertThrowsError(try invalid.feed(Data([0x64, 0x61, 0x74, 0x61, 0x3a, 0xff, 0x0a])))
    }
    func testMalformedJSONAndErrorEnvelope() {
        for text in ["{", "{}", "{\"choices\":\"wrong\"}", "{\"error\":{\"message\":\"bad key\"}}"] {
            XCTAssertThrowsError(try ChatEnvelope.decode(Data(text.utf8)))
        }
    }
    func testReasoningAndUsageSeparate() throws {
        let e = try ChatEnvelope.decode(Data("{\"choices\":[{\"delta\":{\"reasoning_content\":\"think\",\"content\":\"answer\"}}],\"usage\":{\"total_tokens\":8}}".utf8))
        XCTAssertEqual(e.choices?.first?.delta?.reasoning_content, "think")
        XCTAssertEqual(e.choices?.first?.delta?.content, "answer")
        XCTAssertEqual(e.usage?.total_tokens, 8)
    }
}

final class StorageTests: XCTestCase {
    func testSQLiteRoundTripAndDeletion() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("test.sqlite")
        let c = Conversation(providerID: Provider.deepSeek.id, messages: [Message(role: .user, content: "persist me")])
        do { let db = try LocalDatabase(url: url); try db.save([c], key: "history") }
        let db = try LocalDatabase(url: url)
        XCTAssertEqual(try db.load("history", as: [Conversation].self), [c])
        try db.delete("history")
        XCTAssertNil(try db.load("history", as: [Conversation].self))
    }
    func testProviderManagementPersistsReferencesOnly() throws {
        let db = try LocalDatabase(inMemory: true)
        var p = Provider.deepSeek
        p.customHeaders = ["X-Client": "AkiChat"]
        try db.save([p], key: "providers")
        var loaded = try XCTUnwrap(db.load("providers", as: [Provider].self))
        XCTAssertEqual(loaded, [p]); XCTAssertFalse(String(decoding: try JSONEncoder().encode(p), as: UTF8.self).contains("apiKey\""))
        loaded[0].modelID = "custom-model"; try db.save(loaded, key: "providers")
        XCTAssertEqual(try db.load("providers", as: [Provider].self)?.first?.modelID, "custom-model")
        try db.save([Provider](), key: "providers")
        XCTAssertEqual(try db.load("providers", as: [Provider].self)?.count, 0)
    }
    func testCorruptedRecordDoesNotBecomeEmptyHistory() throws {
        let db = try LocalDatabase(inMemory: true)
        try db.save("invalid", key: "history")
        XCTAssertThrowsError(try db.load("history", as: [Conversation].self))
    }
    func testExportAndImport() throws {
        let c = Conversation(title: "Export", providerID: Provider.deepSeek.id, messages: [Message(role: .user, content: "hello"), Message(role: .assistant, content: "world", reasoning: "thinking")])
        let json = try ExportService.json([c])
        XCTAssertEqual(try ExportService.decode(json), [c])
        let markdown = ExportService.markdown(c)
        XCTAssertTrue(markdown.contains("# Export")); XCTAssertTrue(markdown.contains("world")); XCTAssertTrue(markdown.contains("<details>"))
        XCTAssertFalse(String(decoding: json, as: UTF8.self).contains("apiKeyReference"))
        XCTAssertThrowsError(try ExportService.decode(Data("{\"version\":99,\"conversations\":[]}".utf8)))
    }
    func testRestoreKeepsUnresolvedPinUntilDiscoveryOrExplicitChoice() throws {
        let provider = Provider.deepSeek
        let base = ModelRecord(id: provider.modelID, name: "Default")
        let missing = ModelRecord(id: "not-yet-listed", name: "Original")
        var original = Conversation(title: "Pending", providerID: provider.id)
        original.options.modelID = missing.id
        original.options.context.calibration = 1.7
        original.options.hubReasoningEffort = "low"
        let backup = try ExportService.json([original])
        for partial in [false, true] {
            let db = try LocalDatabase(inMemory: true)
            try db.save([provider], key: "providers.v1")
            if partial {
                let catalog = ModelCatalog(id: provider.id, models: [base], syncedAt: Date())
                try db.save([catalog], key: "catalogs.v2")
            }
            let store = AppStore(database: db)
            try store.importArchive(backup)
            XCTAssertTrue(store.notice?.contains("已保留原模型绑定") == true)
            let copy = try XCTUnwrap(store.conversations.last)
            store.selectConversation(copy.id)
            XCTAssertNil(store.provider)
            XCTAssertEqual(store.selectedModelLabel, missing.id)
            XCTAssertEqual(copy.options.context.calibration, 1.7)
            XCTAssertEqual(copy.options.hubReasoningEffort, "low")
            if partial {
                store.selectModel(providerID: provider.id, modelID: base.id)
                XCTAssertEqual(store.provider?.modelID, base.id)
                XCTAssertNil(store.current?.options.context.calibration)
                XCTAssertEqual(store.current?.options.hubReasoningEffort, "default")
            } else {
                XCTAssertTrue(store.saveModel(missing, providerID: provider.id))
                XCTAssertEqual(store.provider?.modelID, missing.id)
                XCTAssertEqual(store.current?.options.context.calibration, 1.7)
                XCTAssertEqual(store.current?.options.hubReasoningEffort, "low")
            }
        }
    }

    func testRestoreBackupAfterDeletingPinnedModel() throws {
        let db = try LocalDatabase(inMemory: true)
        let provider = Provider.deepSeek
        let base = ModelRecord(id: provider.modelID, name: "Default")
        var removed = ModelRecord(id: "removed-model", name: "Removed")
        removed.manual = true
        let kept = ModelRecord(id: "kept-model", name: "Kept")
        try db.save([provider], key: "providers.v1")
        try db.save([ModelCatalog(id: provider.id, models: [base, removed, kept])], key: "catalogs.v2")
        var first = Conversation(title: "Removed", providerID: provider.id,
                                 messages: [Message(role: .user, content: "hello")])
        first.options.modelID = removed.id
        first.options.context.calibration = 1.7
        first.options.hubReasoningEffort = "low"
        var second = Conversation(title: "Kept", providerID: provider.id)
        second.options = first.options
        second.options.modelID = kept.id
        try db.save([first, second], key: "conversations.v1")
        let store = AppStore(database: db)
        store.selectConversation(first.id)
        store.setDraft("unsent")
        let backup = store.exportConversations()
        store.deleteModel(removed.id, providerID: provider.id)
        let done = expectation(description: "reimport after catalog change")
        ShareFile.prepare(.backup(backup)) { result in
            do {
                let url = try result.get().url
                store.importArchive(from: url) { error in
                    defer { try? FileManager.default.removeItem(at: url); done.fulfill() }
                    XCTAssertNil(error)
                    XCTAssertEqual(store.conversations.count, 4)
                    XCTAssertEqual(store.selectedID, first.id)
                    XCTAssertTrue(store.notice?.contains("1 个会话的原模型") == true)
                    let copies = store.conversations.filter { $0.id != first.id && $0.id != second.id }
                    guard let copy = copies.first(where: { $0.title == first.title }),
                          let other = copies.first(where: { $0.title == second.title }) else {
                        return XCTFail("Missing imported copies")
                    }
                    XCTAssertEqual(other.options.modelID, kept.id)
                    XCTAssertEqual(other.options.context.calibration, 1.7)
                    XCTAssertEqual(other.options.hubReasoningEffort, "low")
                    XCTAssertNil(copy.options.modelID)
                    XCTAssertNil(copy.options.context.calibration)
                    XCTAssertEqual(copy.options.hubReasoningEffort, "default")
                    XCTAssertEqual(copy.messages, first.messages)
                    store.selectConversation(copy.id)
                    XCTAssertEqual(store.draft, "unsent")
                    XCTAssertEqual(store.provider?.id, provider.id)
                    XCTAssertEqual(store.provider?.modelID, provider.modelID)
                }
            } catch { XCTFail(error.localizedDescription); done.fulfill() }
        }
        wait(for: [done], timeout: 10)
    }

    func testChatShareFilesAndRestoreAsCopy() throws {
        let db = try LocalDatabase(inMemory: true)
        let code = "```swift\n" + String(repeating: "print(\"秋天🍂\")\n", count: 2000) + "```"
        let c = Conversation(title: "私人标题\n第二行", providerID: Provider.deepSeek.id,
                             messages: [Message(role: .user, content: "中文问题"),
                                        Message(role: .assistant, content: code, state: .stopped)])
        try db.save([c], key: "conversations.v1")
        let store = AppStore(database: db)
        store.setDraft("未发送草稿")
        let snapshot = store.exportConversations()
        let md = expectation(description: "read Markdown")
        ShareFile.prepare(.markdown(try XCTUnwrap(snapshot.first))) { result in
            defer { md.fulfill() }
            do {
                let url = try result.get().url
                defer { try? FileManager.default.removeItem(at: url) }
                XCTAssertEqual(url.pathExtension, "md")
                XCTAssertFalse(url.lastPathComponent.contains("私人标题"))
                let text = try String(contentsOf: url, encoding: .utf8)
                XCTAssertTrue(text.hasPrefix("# 私人标题 第二行\n"))
                XCTAssertTrue(text.contains("## 你 · ")); XCTAssertTrue(text.contains("中文问题"))
                XCTAssertTrue(text.contains(code)); XCTAssertTrue(text.contains("已停止"))
                XCTAssertFalse(text.contains("未发送草稿"))
            } catch { XCTFail(error.localizedDescription) }
        }
        let restored = expectation(description: "restore shared JSON file")
        ShareFile.prepare(.backup(snapshot)) { result in
            do {
                let url = try result.get().url
                XCTAssertEqual(url.pathExtension, "json")
                let text = try String(contentsOf: url, encoding: .utf8)
                for key in ["apiKeyReference", "baseURL", "customHeaders", "Authorization"] {
                    XCTAssertFalse(text.contains(key))
                }
                store.importArchive(from: url) { error in
                    defer { try? FileManager.default.removeItem(at: url); restored.fulfill() }
                    XCTAssertNil(error)
                    XCTAssertEqual(store.conversations.count, 2)
                    XCTAssertEqual(store.selectedID, c.id)
                    XCTAssertNotEqual(store.conversations.last?.id, c.id)
                    XCTAssertEqual(store.conversations.last?.messages, c.messages)
                    XCTAssertEqual(store.conversations.last?.draft, "未发送草稿")
                }
            } catch { XCTFail(error.localizedDescription); restored.fulfill() }
        }
        wait(for: [md, restored], timeout: 10)
    }
    func testDuplicateIDsRejected() throws {
        let c = Conversation(providerID: Provider.deepSeek.id)
        XCTAssertThrowsError(try ExportService.decode(ExportService.json([c, c])))
    }
    func testMarkdownBlocks() {
        let blocks = MarkdownParser.blocks("# Heading\n\n- Item\n\n> Quote\n\n```swift\nlet x = 1\n```\n\n| A | B |\n|---|---|\n| 1 | 2 |")
        XCTAssertEqual(blocks.map(\.kind), [.heading(1), .paragraph, .quote, .code("swift"), .table])
    }
    func testInlineCodeStaysLiteralAndLinksAreNative() {
        let result = InlineMarkdown.render("`**literal**` **bold** _italic_ [link](https://example.com)", size: 16, color: .label, bold: false, enabled: true)
        XCTAssertEqual(result.string, "**literal** bold italic link")
        XCTAssertNotNil(result.attribute(.link, at: result.length - 1, effectiveRange: nil))
    }
    func testMinimumOSVersion() {
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "MinimumOSVersion") as? String, "14.0")
    }
}

final class LayoutTests: XCTestCase {
    func testIPhoneXRLightAndDarkLayout() throws {
        let database = try LocalDatabase(inMemory: true)
        let draw = {
            let store = AppStore(database: database)
            let host = UIHostingController(rootView: ChatView().environmentObject(store).accentColor(Theme.accent))
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 414, height: 896))
            window.rootViewController = host
            window.makeKeyAndVisible()
            defer { window.isHidden = true }
            for style in [UIUserInterfaceStyle.light, .dark] {
                window.overrideUserInterfaceStyle = style
                window.layoutIfNeeded(); host.view.layoutIfNeeded()
                XCTAssertEqual(host.view.bounds.width, 414)
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image { context in
                    window.layer.render(in: context.cgContext)
                }
                let attachment = XCTAttachment(image: image)
                attachment.name = style == .dark ? "iPhone-XR-dark" : "iPhone-XR-light"
                attachment.lifetime = .keepAlways
                self.add(attachment)
                XCTAssertNotNil(image.cgImage)
            }
        }
        if Thread.isMainThread { draw() } else { DispatchQueue.main.sync(execute: draw) }
    }
}

final class MockURLProtocol: URLProtocol {
    static var handler: ((URLRequest, URLProtocolClient, MockURLProtocol) -> Void)?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { if let client = client { Self.handler?(request, client, self) } }
    override func stopLoading() {}
}

final class TransportTests: XCTestCase {
    override func tearDown() { MockURLProtocol.handler = nil; super.tearDown() }
    func run(stream: Bool, wire: ChatWire = .chat, status: Int = 200, chunks: [Data], error: Error? = nil, update: @escaping (ChatSnapshot) -> Void = { _ in }, verify: @escaping (Result<ChatSnapshot, Error>) -> Void) {
        let finished = expectation(description: "transport completes")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        MockURLProtocol.handler = { request, client, proto in
            client.urlProtocol(proto, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": stream ? "text/event-stream" : "application/json"])!, cacheStoragePolicy: .notAllowed)
            for data in chunks { client.urlProtocol(proto, didLoad: data) }
            if let error = error { client.urlProtocol(proto, didFailWithError: error) }
            else { client.urlProtocolDidFinishLoading(proto) }
        }
        let transport = ChatTransport()
        transport.start(request: URLRequest(url: URL(string: "https://mock.invalid/chat/completions")!), wire: wire, stream: stream, configuration: configuration, onUpdate: { snapshot in
            XCTAssertTrue(Thread.isMainThread); update(snapshot)
        }, completion: { result in XCTAssertTrue(Thread.isMainThread); verify(result); finished.fulfill() })
        wait(for: [finished], timeout: 5)
        withExtendedLifetime(transport) {}
    }
    func testMessagesAndResponsesThroughDelegate() {
        let anthropic = [
            #"{"type":"message_start","message":{"usage":{"input_tokens":5}}}"#,
            #"{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#,
            #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"中文"}}"#,
            #"{"type":"content_block_stop","index":0}"#,
            #"{"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":2}}"#,
            #"{"type":"message_stop"}"#
        ]
        let response = #"{"status":"completed","output":[{"type":"message","content":[{"type":"output_text","text":"中文"}]}],"usage":{"input_tokens":5,"output_tokens":2}}"#
        let responses = [#"{"type":"response.output_text.delta","delta":"中文"}"#,
                         "{\"type\":\"response.completed\",\"response\":" + response + "}"]
        let message = #"{"type":"message","content":[{"type":"text","text":"中文"}],"usage":{"input_tokens":5,"output_tokens":2},"stop_reason":"end_turn"}"#
        func verify(_ result: Result<ChatSnapshot, Error>) {
            XCTAssertEqual(try? result.get().content, "中文")
            XCTAssertEqual(try? result.get().usage?.total_tokens, 7)
        }
        for (wire, events, body) in [(ChatWire.messages, anthropic, message), (.responses, responses, response)] {
            let bytes = Data(events.map { "data: " + $0 + "\n\n" }.joined().utf8)
            run(stream: true, wire: wire, chunks: bytes.map { Data([$0]) }, verify: verify)
            run(stream: false, wire: wire, chunks: [Data(body.utf8)], verify: verify)
            for end in ["", "data: {\"type\":\"error\"}\n\n", "data: [DONE]\n\n"] {
                let bad = events.dropLast().map { "data: " + $0 + "\n\n" }.joined() + end
                var partial = ""
                run(stream: true, wire: wire, chunks: [Data(bad.utf8)], update: { partial = $0.content }) { result in
                    if case .success = result { XCTFail("missing terminal event") }
                    XCTAssertEqual(partial, "中文")
                }
            }
        }
    }
    func testControlEventsDoNotPublishSnapshots() throws {
        for (wire, event) in [(ChatWire.messages, #"{"type":"ping"}"#),
                              (.responses, #"{"type":"response.in_progress"}"#)] {
            var decoder = WireDecoder(wire)
            var snapshot = ChatSnapshot(content: String(repeating: "长回答", count: 10000))
            for _ in 0..<100 {
                XCTAssertFalse(try decoder.consume(Data(event.utf8), streaming: true, snapshot: &snapshot))
            }
            // EOF still fails, but no blank update should be flushed by complete().
            run(stream: true, wire: wire, chunks: [Data("data: \(event)\n\n".utf8)],
                update: { _ in XCTFail("Control event reached the UI") }) { result in
                if case .success = result { XCTFail("Missing terminal event") }
            }
        }
    }

    func testIncompleteResponsesExtendSplitGraphemes() {
        let events = [
            #"{"type":"response.output_text.delta","delta":"工作👩"}"#,
            #"{"type":"response.reasoning_summary_text.delta","delta":"好👍"}"#,
            #"{"type":"response.incomplete","response":{"status":"incomplete","incomplete_details":{"reason":"max_output_tokens"},"output":[{"type":"message","content":[{"type":"output_text","text":"工作👩‍💻完成"}]},{"type":"reasoning","summary":[{"type":"summary_text","text":"好👍🏽继续"}]}]}}"#
        ]
        let bytes = Data(events.map { "data: " + $0 + "\n\n" }.joined().utf8)
        for chunks in [[bytes], bytes.map { Data([$0]) }] {
            run(stream: true, wire: .responses, chunks: chunks) { result in
                XCTAssertEqual(try? result.get().content, "工作👩‍💻完成")
                XCTAssertEqual(try? result.get().reasoning, "好👍🏽继续")
                XCTAssertEqual(try? result.get().finishReason, "length")
            }
        }
    }

    func testIncompleteResponsesPreserveDeltasAndUsage() {
        let deltas = [
            #"{"type":"response.reasoning_summary_text.delta","delta":"推理摘要"}"#,
            #"{"type":"response.output_text.delta","delta":"原始回答"}"#
        ]
        for (reason, tail, expected) in [("max_output_tokens", "原始", "原始回答"),
                                         ("other", "原始", "原始回答"),
                                         ("other", "原始回答新增", "原始回答新增")] {
            let end = #"{"type":"response.incomplete","response":{"status":"incomplete","incomplete_details":{"reason":"\#(reason)"},"usage":{"input_tokens":5,"output_tokens":4},"output":[{"type":"reasoning","summary":[{"text":"推理"}]},{"type":"message","content":[{"type":"output_text","text":"\#(tail)"}]}]}}"#
            let bytes = Data((deltas + [end]).map { "data: " + $0 + "\n\n" }.joined().utf8)
            var latest = ChatSnapshot()
            run(stream: true, wire: .responses, chunks: [bytes], update: { latest = $0 }) { result in
                XCTAssertEqual(latest.content, expected)
                XCTAssertEqual(latest.reasoning, "推理摘要")
                XCTAssertEqual(latest.usage?.total_tokens, 9)
                if reason == "max_output_tokens" {
                    XCTAssertEqual(try? result.get().finishReason, "length")
                } else if case .success = result { XCTFail("Unexpected completion") }
            }
        }
    }

    func testRealDelegateStreamingWithFragmentedMock() {
        let data = Data("data: {\"choices\":[{\"delta\":{\"reasoning_content\":\"思考\"}}]}\n\ndata: {\"choices\":[{\"delta\":{\"content\":\"回答\"},\"finish_reason\":\"stop\"}]}\n\ndata: {\"choices\":[],\"usage\":{\"total_tokens\":9}}\n\ndata: [DONE]\n\n".utf8)
        run(stream: true, chunks: data.map { Data([$0]) }) { result in
            guard case .success(let snapshot) = result else { return XCTFail("Expected success") }
            XCTAssertEqual(snapshot.content, "回答"); XCTAssertEqual(snapshot.reasoning, "思考"); XCTAssertEqual(snapshot.usage?.total_tokens, 9)
        }
    }
    func testNonStreaming() {
        run(stream: false, chunks: [Data("{\"choices\":[{\"message\":{\"content\":\"OK\"}}]}".utf8)]) { result in
            XCTAssertEqual(try? result.get().content, "OK")
        }
    }
    func testHTTPErrorDoesNotExposeResponseBody() {
        run(stream: false, status: 401, chunks: [Data("secret-error-body".utf8)]) { result in
            guard case .failure(let error) = result else { return XCTFail("Expected HTTP error") }
            XCTAssertTrue(error.localizedDescription.contains("401")); XCTAssertFalse(error.localizedDescription.contains("secret-error-body"))
        }
    }
    func testMalformedLineDoesNotDiscardEarlierEventsInSameChunk() {
        var data = Data("data: {\"choices\":[{\"delta\":{\"reasoning_content\":\"思考\"}}]}\n\ndata: {\"choices\":[{\"delta\":{\"content\":\"保留这段\"}}]}\n\ndata: ".utf8)
        data.append(contentsOf: [0xff, 10, 10])
        var snapshot = ChatSnapshot()
        run(stream: true, chunks: [data], update: { snapshot = $0 }) { result in
            guard case .failure = result else { return XCTFail("Corrupt stream must fail") }
            XCTAssertEqual(snapshot.reasoning, "思考")
            XCTAssertEqual(snapshot.content, "保留这段")
        }
    }
    func testPrematureEOF() {
        run(stream: true, chunks: [Data("data: {\"choices\":[{\"delta\":{\"content\":\"partial\"}}]}\n\n".utf8)]) { result in
            if case .success = result { XCTFail("Incomplete stream must fail") }
        }
    }
    func testInvalidJSON() {
        run(stream: true, chunks: [Data("data: invalid\n\n".utf8)]) { result in
            if case .success = result { XCTFail("Malformed JSON must fail") }
        }
    }
    func testTimeout() {
        run(stream: false, chunks: [], error: URLError(.timedOut)) { result in
            guard case .failure(let error) = result else { return XCTFail("Expected timeout") }
            XCTAssertEqual((error as? URLError)?.code, .timedOut)
        }
    }
    func testCancellationCompletesExactlyOnce() {
        for wire in ChatWire.allCases {
            let completed = expectation(description: "cancelled")
            let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [MockURLProtocol.self]
            MockURLProtocol.handler = { _, _, _ in }
            let transport = ChatTransport()
            transport.start(request: URLRequest(url: URL(string: "https://mock.invalid")!), wire: wire, stream: true, configuration: configuration, onUpdate: { _ in }, completion: { result in
                guard case .failure(let error) = result else { return XCTFail("Expected cancellation") }
                XCTAssertEqual((error as? URLError)?.code, .cancelled); completed.fulfill()
            })
            transport.cancel(); wait(for: [completed], timeout: 5)
        }
    }
}
