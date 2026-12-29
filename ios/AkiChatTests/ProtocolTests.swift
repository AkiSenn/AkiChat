import XCTest
@testable import AkiChat

final class ProtocolTests: XCTestCase {
    func testLegacyHubMigrationKeepsIdentityAndConversation() throws {
        let db = try LocalDatabase(inMemory: true)
        var hub = Provider.workBuddy
        hub.apiKeyReference = UUID().uuidString
        hub.baseURL = "https://mock.invalid/team/v1"
        hub.modelID = "hub-test"
        hub.customHeaders = ["X-Team": "test"]
        hub.options.workBuddy?.fixedEffort = "high"
        var ambiguous = hub
        ambiguous.id = UUID()
        ambiguous.options.chatPath = "/custom"
        var chat = Conversation(providerID: hub.id, messages: [Message(role: .user, content: "历史")])
        chat.draft = "草稿"
        try db.save([hub, ambiguous], key: "providers.v1")
        try db.save([chat], key: "conversations.v1")
        let store = AppStore(database: db)
        let done = expectation(description: "save")
        store.flushPersistence { done.fulfill() }
        wait(for: [done], timeout: 3)
        let restored = AppStore(database: db)
        var expected = hub
        expected.options.wire = .chat
        expected.options.legacyGatewayDefaults = true
        expected.kind = .openAI
        ambiguous.kind = .openAI
        ambiguous.options.legacyGatewayDefaults = true
        XCTAssertEqual(expected.migratedProtocol(), expected)
        XCTAssertEqual(restored.providers, [expected, ambiguous])
        XCTAssertEqual(restored.current?.providerID, hub.id)
        XCTAssertEqual(restored.messages, chat.messages)
        XCTAssertEqual(restored.draft, "草稿")
        XCTAssertEqual(try expected.endpoint().path, "/team/v1/chat/completions")
        XCTAssertThrowsError(try ambiguous.apiRequest(key: "mock"))
        XCTAssertThrowsError(try ambiguous.apiRequest(key: "mock", models: true))
        ambiguous.chooseProtocol(.chat)
        XCTAssertEqual(try ambiguous.endpoint().path, "/team/v1/custom")
    }

    func testConfirmLegacyStandardRouteUsesChosenProtocol() throws {
        for old in [ChatWire.responses, .messages] {
            var legacy = Provider.newCompatible
            legacy.baseURL = "https://mock.invalid/team/v1"
            legacy.options.wire = nil
            legacy.options.chatPath = old.path
            XCTAssertTrue(legacy.needsProtocolChoice)
            XCTAssertThrowsError(try legacy.apiRequest(key: "mock"))
            for choice in ChatWire.allCases {
                var edited = legacy
                edited.chooseProtocol(choice)
                XCTAssertFalse(edited.needsProtocolChoice)
                XCTAssertEqual(try edited.apiRequest(key: "mock").url?.path, "/team" + choice.path)
                XCTAssertEqual(try edited.endpoint(models: true).path, "/team/v1/models")
            }
            legacy.options.chatPath = "/custom/messages"
            legacy.chooseProtocol(.chat)
            XCTAssertEqual(legacy.options.chatPath, "/custom/messages")
            XCTAssertThrowsError(try legacy.endpoint())
        }
    }

    func testForkRequestHistoryAcrossProtocols() throws {
        for wire in ChatWire.allCases {
            var p = Provider.newCompatible
            p.baseURL = "https://mock.invalid"
            p.modelID = "fork-model"
            p.supportsVision = true
            p.chooseProtocol(wire)
            let image = Attachment(jpeg: Data([1, 2]), width: 1, height: 1)
            let question = Message(role: .user, content: "before", images: [image])
            let answer = Message(role: .assistant, content: "selected", reasoning: "private reasoning")
            let later = Message(role: .user, content: "future turn")
            var source = Conversation(providerID: p.id, messages: [question, answer, later])
            source.options.modelID = p.modelID
            let summary = SummaryVersion(text: "future summary", coveredMessageIDs: [answer.id, later.id],
                                         providerID: p.id, modelID: p.modelID)
            source.summaries = [summary]
            source.activeSummaryID = summary.id
            var fork = try XCTUnwrap(source.fork(through: answer.id))
            XCTAssertNil(fork.activeSummaryID)
            XCTAssertEqual(fork.summaries?.count, 0)
            XCTAssertEqual(fork.messages.first?.images, [image])
            XCTAssertEqual(fork.options, source.options)
            fork.messages.append(Message(role: .user, content: "continue"))
            let request = try RequestBuilder.make(provider: p, key: "mock", conversation: fork, settings: AppSettings(), stream: true)
            let data = try XCTUnwrap(request.httpBody)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let history = try XCTUnwrap(body[wire == .responses ? "input" : "messages"] as? [[String: Any]])
            let roles = history.compactMap { $0["role"] as? String }.filter { $0 != "system" }
            XCTAssertEqual(roles, ["user", "assistant", "user"])
            XCTAssertEqual(history.first { $0["role"] as? String == "assistant" }?["content"] as? String, "selected")
            let json = String(decoding: data, as: UTF8.self)
            XCTAssertFalse(json.contains("future"))
            XCTAssertFalse(json.contains("private reasoning"))
        }
    }

    func testDistinctRequestsAndImageBlocks() throws {
        XCTAssertEqual(ChatWire.allCases.count, 3)
        for wire in ChatWire.allCases {
            var p = Provider.newCompatible
            p.modelID = "chosen"
            p.supportsVision = true
            p.chooseProtocol(wire)
            for base in ["https://mock.invalid", "https://mock.invalid/v1", "https://mock.invalid" + wire.path + "/"] {
                p.baseURL = base
                XCTAssertEqual(try p.endpoint().path, wire.path)
                XCTAssertEqual(try p.endpoint(models: true).path, "/v1/models")
            }
            p.baseURL = wire == .messages ? "https://api.anthropic.com" : "https://api.openai.com"
            let image = Attachment(jpeg: Data([1, 2]), width: 1, height: 1)
            var c = Conversation(providerID: p.id)
            c.messages = [Message(role: .user, content: "图", images: [image])]
            var settings = AppSettings()
            settings.systemPrompt = "测试"
            let req = try RequestBuilder.make(provider: p, key: "mock", conversation: c, settings: settings, stream: true)
            for request in [req, try p.apiRequest(key: "mock", models: true)] {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), wire == .messages ? nil : "Bearer mock")
                XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), wire == .messages ? "mock" : nil)
                XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), wire == .messages ? "2023-06-01" : nil)
            }
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(req.httpBody)) as? [String: Any])
            XCTAssertEqual(body["model"] as? String, "chosen")
            let history = try XCTUnwrap(body[wire == .responses ? "input" : "messages"] as? [[String: Any]])
            let parts = try XCTUnwrap(history.last?["content"] as? [[String: Any]])
            XCTAssertEqual(parts.last?["type"] as? String, wire == .messages ? "image" : (wire == .responses ? "input_image" : "image_url"))
            if wire != .chat {
                XCTAssertNotNil(body[wire == .messages ? "system" : "instructions"])
                XCTAssertNotNil(body[wire == .messages ? "max_tokens" : "max_output_tokens"])
                XCTAssertNil(body["stream_options"])
                XCTAssertFalse(history.contains { $0["role"] as? String == "system" })
            }
        }
    }
}
