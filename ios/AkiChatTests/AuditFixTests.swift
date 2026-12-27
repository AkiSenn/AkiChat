import XCTest
import Combine
import UIKit
@testable import AkiChat

final class AuditFixTests: XCTestCase {
    override func tearDown() { MockURLProtocol.handler = nil; super.tearDown() }
    private func flush(_ store: AppStore) {
        let done = expectation(description: "storage barrier")
        store.flushPersistence { done.fulfill() }
        wait(for: [done], timeout: 10)
    }

    // MARK: - P0 Data Integrity

    func testClearCurrentCharacterConversationReimportsCleanly() throws {
        let db = RecordingDatabase()
        let store = AppStore(database: db)
        let card = try CharacterCardParser.json(CharacterCardTests.fixture())
        let providerID = try XCTUnwrap(store.providers.first?.id)
        let modelID = try XCTUnwrap(store.providers.first?.modelID)
        try store.newCharacterConversation(card, greeting: 0, providerID: providerID, modelID: modelID)
        XCTAssertNotNil(store.current?.character?.greetingMessageID)
        store.clearCurrent()
        XCTAssertTrue(store.messages.isEmpty)
        XCTAssertNil(store.current?.character?.greetingMessageID)
        let exported = try ExportService.json(store.exportConversations())
        let decoded = try ExportService.decode(exported)
        XCTAssertEqual(decoded.count, store.conversations.count)
    }

    func testImportArchiveRebindsUnknownProviderAndClearsStaleModelID() throws {
        let db = RecordingDatabase()
        let store = AppStore(database: db)
        var foreign = Conversation(title: "Imported", providerID: UUID(), messages: [Message(role: .user, content: "hi")])
        foreign.options.modelID = "nonexistent-foreign-model"
        foreign.options.context.calibration = 1.7
        let data = try ExportService.json([foreign])
        try store.importArchive(data)
        let imported = try XCTUnwrap(store.conversations.first(where: { $0.title == "Imported" }))
        XCTAssertEqual(imported.providerID, store.providers[0].id)
        XCTAssertNil(imported.options.modelID)
        XCTAssertNil(imported.options.context.calibration)
        store.selectConversation(imported.id)
        XCTAssertNotNil(store.provider)
    }

    func testManualModelRenameAndDeletionKeepProviderValid() throws {
        let db = RecordingDatabase()
        var custom = Provider.newCompatible
        custom.name = "Custom"; custom.baseURL = "https://mock.invalid/v1"
        try db.save([custom], key: "providers.v1")
        let store = AppStore(database: db)
        var m1 = ModelRecord(id: "m1", name: "Model 1"); m1.manual = true
        var m2 = ModelRecord(id: "m2", name: "Model 2"); m2.manual = true
        store.saveModel(m1, providerID: custom.id)
        store.saveModel(m2, providerID: custom.id)
        try store.chooseDefaultModel(providerID: custom.id, modelID: "m1")
        XCTAssertEqual(store.provider?.modelID, "m1")

        let before = store.models(for: custom.id)
        var collision = m1
        collision.id = m2.id
        collision.favorite = true
        XCTAssertFalse(store.saveModel(collision, providerID: custom.id, replacingID: ""))
        XCTAssertFalse(store.saveModel(collision, providerID: custom.id, replacingID: m1.id))
        XCTAssertEqual(store.models(for: custom.id), before)
        XCTAssertEqual(store.provider?.modelID, m1.id)
        XCTAssertEqual(store.current?.options.modelID, m1.id)

        var renamed = m1; renamed.id = "m1-renamed"; renamed.name = "Renamed 1"
        store.saveModel(renamed, providerID: custom.id, replacingID: "m1")
        XCTAssertEqual(store.models(for: custom.id).map(\.id), ["m1-renamed", "m2"])
        XCTAssertEqual(store.provider?.modelID, "m1-renamed")

        store.deleteModel("m1-renamed", providerID: custom.id)
        XCTAssertEqual(store.providers.first(where: { $0.id == custom.id })?.modelID, "m2")
        XCTAssertEqual(store.provider?.modelID, "m2")

        store.deleteModel("m2", providerID: custom.id)
        XCTAssertTrue(store.models(for: custom.id).isEmpty)
        XCTAssertEqual(store.providers.first(where: { $0.id == custom.id })?.modelID, "")
    }

    func testDeleteProviderCleansCatalogSearchAndSummaryReferences() throws {
        let db = RecordingDatabase()
        let ds1 = Provider.deepSeek
        var ds2 = Provider.deepSeek; ds2.id = UUID(); ds2.name = "DS2"; ds2.apiKeyReference = UUID().uuidString
        try KeychainStore.write("key-ds2", reference: ds2.apiKeyReference)
        defer { try? KeychainStore.delete(ds2.apiKeyReference) }
        try db.save([ds1, ds2], key: "providers.v1")
        try db.save([ModelCatalog(id: ds2.id, models: [ModelRecord(id: "deepseek-flash", name: "Flash")])], key: "catalogs.v2")
        let store = AppStore(database: db)
        store.selectSearchProvider(ds2.id)
        store.updateConversationOption(\.context.summaryProviderID, ds2.id)
        store.updateConversationOption(\.context.summaryModelID, "deepseek-flash")
        XCTAssertEqual(store.searchProvider?.id, ds2.id)
        try store.deleteProvider(ds2.id)
        XCTAssertFalse(store.catalogs.contains(where: { $0.id == ds2.id }))
        XCTAssertNil(store.settings.options.searchProviderID)
        XCTAssertEqual(store.searchProvider?.id, ds1.id)
        XCTAssertNil(store.current?.options.context.summaryProviderID)
        XCTAssertNil(store.current?.options.context.summaryModelID)
    }

    func testSearchProvidersAcceptsUppercaseHTTPSHost() throws {
        let db = RecordingDatabase()
        var ds = Provider.deepSeek; ds.baseURL = "  HTTPS://API.DEEPSEEK.COM  "
        try db.save([ds], key: "providers.v1")
        let store = AppStore(database: db)
        XCTAssertEqual(store.searchProviders.map(\.id), [ds.id])
    }

    func testUnreferencedCharacterAssetIsCleanedOnDeletion() throws {
        let png = CharacterCardTests.embedded([CharacterCardTests.chunk("tEXt", Data("chara\0".utf8) + (try CharacterCardTests.fixture()).base64EncodedData())])
        let imported = try CharacterCardParser.parse(png)
        let store = AppStore(database: RecordingDatabase())
        let saved = expectation(description: "character saved")
        var savedID: UUID?
        store.saveCharacter(imported) { result in
            savedID = try? result.get()
            saved.fulfill()
        }
        wait(for: [saved], timeout: 10)
        let id = try XCTUnwrap(savedID)
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let assetURL = support.appendingPathComponent("CharacterAssets/" + id.uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: assetURL) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: assetURL.path))
        store.deleteCharacter(id)
        flush(store)
        XCTAssertFalse(FileManager.default.fileExists(atPath: assetURL.path))
    }

    // MARK: - P2 Sharded LocalDatabase Persistence

    func testShardedLocalDatabaseMigratesLegacyAndWritesOnlyDirtyConversation() throws {
        let db = try LocalDatabase(inMemory: true)
        let p = Provider.deepSeek
        try db.save([p], key: "providers.v1")
        let initial = (0..<5).map { i in
            Conversation(title: "Chat \(i)", providerID: p.id, updatedAt: Date(timeIntervalSince1970: Double(1000 - i)),
                         messages: [Message(role: .user, content: "msg \(i)")])
        }
        try db.save(initial, key: "conversations.v1")

        let store = AppStore(database: db)
        flush(store)
        XCTAssertEqual(try db.load("conversations.v1", as: [Conversation].self)?.count, 5)

        store.setDraft("incremental-edit")
        flush(store)
        XCTAssertEqual(db.lastWrittenConversationShardCount, 1)

        let restarted = AppStore(database: db)
        XCTAssertEqual(restarted.conversations.count, 5)
        XCTAssertEqual(restarted.draft, "incremental-edit")

        let victimID = initial[3].id
        restarted.deleteConversation(victimID)
        flush(restarted)
        XCTAssertEqual(try db.loadConversations()?.count, 4)

        // Corrupting one shard must fail loading rather than silently dropping conversations.
        try db.save("corrupted-payload", key: LocalDatabase.conversationItemPrefix + initial[0].id.uuidString)
        XCTAssertThrowsError(try db.loadConversations())
    }

    // MARK: - P1 SSE, Transport, Reasoning, Endpoints & Summary

    func testSSEHandlesTrailingDoneWithoutBlankLineAndReasoningAndEmptyToolDelta() throws {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [MockURLProtocol.self]
        let streamDone = expectation(description: "trailing done without blank line")
        MockURLProtocol.handler = { req, client, proto in
            client.urlProtocol(proto, didReceive: HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!, cacheStoragePolicy: .notAllowed)
            client.urlProtocol(proto, didLoad: Data("data: {\"choices\":[{\"delta\":{\"reasoning\":\"step\"}}]}\n\ndata: {\"choices\":[{\"delta\":{\"content\":\"final\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n".utf8))
            client.urlProtocolDidFinishLoading(proto)
        }
        let t1 = ChatTransport()
        t1.start(request: URLRequest(url: URL(string: "https://mock.invalid")!), stream: true, configuration: config, onUpdate: { _ in }) { result in
            let snap = try? result.get()
            XCTAssertEqual(snap?.reasoning, "step")
            XCTAssertEqual(snap?.content, "final")
            streamDone.fulfill()
        }
        wait(for: [streamDone], timeout: 3)

        let toolDone = expectation(description: "empty id delta preserved")
        MockURLProtocol.handler = { req, client, proto in
            client.urlProtocol(proto, didReceive: HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!, cacheStoragePolicy: .notAllowed)
            let chunk1 = "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_real\",\"type\":\"function\",\"function\":{\"name\":\"calculate\",\"arguments\":\"{\\\"expression\\\":\"}}]}}]}\n\n"
            let chunk2 = "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"\",\"type\":\"\",\"function\":{\"arguments\":\"\\\"2+2\\\"}\"}}]},\"finish_reason\":\"tool_calls\"}]}\n\ndata: [DONE]"
            client.urlProtocol(proto, didLoad: Data((chunk1 + chunk2).utf8))
            client.urlProtocolDidFinishLoading(proto)
        }
        let t2 = ChatTransport()
        t2.start(request: URLRequest(url: URL(string: "https://mock.invalid")!), stream: true, configuration: config, onUpdate: { _ in }) { result in
            let call = try? result.get().toolCalls.first
            XCTAssertEqual(call?.id, "call_real")
            XCTAssertEqual(call?.type, "function")
            XCTAssertEqual(call?.function.arguments, "{\"expression\":\"2+2\"}")
            toolDone.fulfill()
        }
        wait(for: [toolDone], timeout: 3)

        let truncatedDone = expectation(description: "reasoning-only length truncation preserved")
        MockURLProtocol.handler = { req, client, proto in
            client.urlProtocol(proto, didReceive: HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!, cacheStoragePolicy: .notAllowed)
            client.urlProtocol(proto, didLoad: Data("data: {\"choices\":[{\"delta\":{\"reasoning_content\":\"long thought\"},\"finish_reason\":\"length\"}]}\n\ndata: [DONE]\n\n".utf8))
            client.urlProtocolDidFinishLoading(proto)
        }
        let t3 = ChatTransport()
        t3.start(request: URLRequest(url: URL(string: "https://mock.invalid")!), stream: true, configuration: config, onUpdate: { _ in }) { result in
            let snap = try? result.get()
            XCTAssertEqual(snap?.reasoning, "long thought")
            XCTAssertEqual(snap?.finishReason, "length")
            truncatedDone.fulfill()
        }
        wait(for: [truncatedDone], timeout: 3)

        // Error envelope surfaces sanitized message without leaking secret-like tokens.
        XCTAssertThrowsError(try ChatEnvelope.decode(Data("{\"error\":{\"message\":\"quota exceeded\"}}".utf8))) { error in
            XCTAssertTrue(error.localizedDescription.contains("quota exceeded"))
        }
        XCTAssertThrowsError(try ChatEnvelope.decode(Data("{\"error\":{\"message\":\"Invalid Bearer sk-super-secret-123\"}}".utf8))) { error in
            XCTAssertFalse(error.localizedDescription.contains("sk-super-secret-123"))
        }
    }

    func testEndpointNormalizesVersionedPrefixesAndEmptyPrefixSkipsBeta() throws {
        let compatible = Provider.newCompatible
        XCTAssertEqual(try Endpoint.chatURL("https://generativelanguage.googleapis.com/v1beta/openai", path: compatible.options.chatPath).path,
                       "/v1beta/openai/chat/completions")
        XCTAssertEqual(try Endpoint.url("https://generativelanguage.googleapis.com/v1beta/openai", path: compatible.options.modelsPath).path,
                       "/v1beta/openai/models")
        XCTAssertEqual(try Endpoint.chatURL("https://ark.cn-beijing.volces.com/api/v3", path: compatible.options.chatPath).path,
                       "/api/v3/chat/completions")
        XCTAssertEqual(try Endpoint.chatURL("https://open.bigmodel.cn/api/paas/v4", path: compatible.options.chatPath).path,
                       "/api/paas/v4/chat/completions")
        XCTAssertEqual(try Endpoint.chatURL("https://api.deepseek.com", path: "/v1/chat/completions", beta: true).path,
                       "/beta/chat/completions")

        var c = Conversation(providerID: Provider.deepSeek.id, messages: [Message(role: .user, content: "hi")])
        c.options.prefixEnabled = true; c.options.assistantPrefix = ""
        let req = try RequestBuilder.make(provider: .deepSeek, key: "  mock-key  ", conversation: c, settings: AppSettings(), stream: false)
        XCTAssertEqual(req.url?.path, "/chat/completions")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer mock-key")
    }

    func testOpenAIModelEffortAndCanDisableOverrides() throws {
        var record = ModelRecord(id: "o3-mini", name: "o3-mini")
        record.overrides.thinking = true
        record.effortOverride = ["low", "medium", "high"]
        record.canDisableThinkingOverride = true
        let merged = ModelDiscovery.merge([ModelRecord(id: "o3-mini", name: "o3-mini")], cached: [record])
        XCTAssertEqual(merged.first?.effortOverride, ["low", "medium", "high"])
        XCTAssertEqual(merged.first?.canDisableThinkingOverride, true)

        let provider = try XCTUnwrap(merged.first).apply(to: .openAI)
        XCTAssertEqual(ThinkingPolicy.levels(provider), ["low", "medium", "high"])
        XCTAssertTrue(ThinkingPolicy.canDisable(provider))
        var c = Conversation(providerID: provider.id, messages: [Message(role: .user, content: "solve")])
        c.thinking = true; c.options.hubReasoningEffort = "medium"
        let reqOn = try RequestBuilder.make(provider: provider, key: "mock", conversation: c, settings: AppSettings(), stream: false)
        let bodyOn = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(reqOn.httpBody)) as? [String: Any])
        XCTAssertEqual(bodyOn["reasoning_effort"] as? String, "medium")
        XCTAssertNil(bodyOn["thinking"])

        c.thinking = false
        let reqOff = try RequestBuilder.make(provider: provider, key: "mock", conversation: c, settings: AppSettings(), stream: false)
        let bodyOff = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(reqOff.httpBody)) as? [String: Any])
        XCTAssertEqual(bodyOff["reasoning_effort"] as? String, "none")
    }

    func testSummaryStripsCodeFencesAndContextCompressionThresholdMatches() throws {
        let fenced = """
        ```json
        {"requirements":["a"],"facts":["b"],"names":[],"decisions":null,"open_tasks":[1],"constraints":[],"references":[]}
        ```
        """
        let normalized = try SummaryService.normalizeSummaryJSON(fenced)
        let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(normalized.utf8)) as? [String: [String]])
        XCTAssertEqual(decoded["requirements"], ["a"])
        XCTAssertEqual(decoded["decisions"], [])
        XCTAssertEqual(decoded["open_tasks"], ["1"])

        var c = Conversation(providerID: Provider.deepSeek.id)
        for i in 0..<5 { c.messages += [Message(role: .user, content: "\(i) " + String(repeating: "字", count: 500)), Message(role: .assistant, content: "答")] }
        c.messages.append(Message(role: .user, content: "latest"))
        c.options.context.inputBudget = 4096; c.options.context.outputBudget = 512
        c.options.context.autoCompress = true; c.options.context.recentTurns = 1; c.options.context.calibration = 1.25
        let before = try ContextManager.plan(provider: .deepSeek, conversation: c, settings: AppSettings(), tools: false)
        XCTAssertEqual(before.needsCompression, ContextManager.shouldCompress(provider: .deepSeek, conversation: c, settings: AppSettings(), tools: false))

        let input = try ContextManager.compressionInput(conversation: c, provider: .deepSeek)
        let summary = SummaryVersion(text: normalized, coveredMessageIDs: input.coveredMessageIDs, providerID: Provider.deepSeek.id, modelID: "deepseek-flash")
        c.summaries = [summary]; c.activeSummaryID = summary.id; c.options.context.strategy = .summary
        let after = try ContextManager.plan(provider: .deepSeek, conversation: c, settings: AppSettings(), tools: false)
        XCTAssertEqual(after.needsCompression, ContextManager.shouldCompress(provider: .deepSeek, conversation: c, settings: AppSettings(), tools: false))
        XCTAssertFalse(after.needsCompression)
    }

    // MARK: - P1 Character Cards (Real SillyTavern V2/V3 Compatibility)

    func testCharacterCardAcceptsNullOptionalsNeutralSillyTavernLoreAndCharaV3() throws {
        let rawObj: [String: Any] = [
            "spec": "chara_card_v3", "spec_version": "3.0",
            "data": [
                "name": "艾琳", "description": "旅者", "personality": "冷静", "scenario": "港口",
                "first_mes": "你好", "mes_example": "",
                "creator_notes": NSNull(), "system_prompt": NSNull(), "post_history_instructions": NSNull(),
                "tags": NSNull(), "extensions": NSNull(), "alternate_greetings": NSNull(),
                "character_book": [
                    "name": "世界书", "token_budget": 512,
                    "entries": [
                        [
                            "keys": ["港口", "码头", "船坞", "海湾", "灯塔", "帆船", "水手", "锚", "潮汐", "航线"],
                            "secondary_keys": NSNull(),
                            "content": "港口是自由贸易城邦。",
                            "enabled": true, "constant": false, "selective": false, "case_sensitive": NSNull(),
                            "insertion_order": 100, "priority": 10, "position": "after_char",
                            "extensions": ["position": 1, "probability": 100, "useProbability": true, "selectiveLogic": 0, "group": "", "sticky": 0, "cooldown": 0, "delay": 0, "vectorized": false, "exclude_recursion": false]
                        ],
                        [
                            "keys": ["港口"], "content": "低概率触发", "enabled": true,
                            "extensions": ["probability": 25]
                        ]
                    ]
                ]
            ]
        ]
        let raw = try JSONSerialization.data(withJSONObject: rawObj, options: [.sortedKeys])
        let record = try CharacterCardParser.json(raw)
        XCTAssertEqual(record.fields.book?.entries.count, 2)
        XCTAssertTrue(record.fields.book?.entries[0].supported == true)
        XCTAssertTrue(record.fields.book?.entries[1].supported == false)
        let active = CharacterPrompt.activated(record, messages: [Message(role: .user, content: "我们在航线尽头见面")])
        XCTAssertEqual(active.ids, [0])

        let png = CharacterCardTests.embedded([CharacterCardTests.chunk("tEXt", Data("chara\0".utf8) + raw.base64EncodedData())])
        let parsedPNG = try CharacterCardParser.parse(png)
        XCTAssertEqual(parsedPNG.record.spec, "chara_card_v3")
    }

    // MARK: - P2 Security, Markdown & Concurrency

    func testPublicURLBlocksTrailingDotsAndMarkdownHandlesFencesListsQuotesTablesLinks() {
        for blocked in ["http://localhost./", "https://printer.local./", "http://foo.localhost./"] {
            XCTAssertNil(ToolPolicy.publicURL(blocked))
        }
        let md = """
        Intro line
        | H1 | H2 |
        |---|---|
        | a | b |
        After line

        > quote 1
        > quote 2

        1. First
        2. Second

        ```markdown
        ~~~
        still code
        ```
        """
        let blocks = MarkdownParser.blocks(md)
        XCTAssertEqual(blocks.map(\.kind), [.paragraph, .table, .paragraph, .quote, .paragraph, .paragraph, .code("markdown")])
        XCTAssertEqual(blocks[3].text, "quote 1\nquote 2")
        XCTAssertTrue(blocks[6].text.contains("~~~"))

        let rendered = InlineMarkdown.render("[Swift](https://en.wikipedia.org/wiki/Swift_(programming_language)) [Local](http://192.168.1.1/admin)", size: 16, color: .label, bold: false, enabled: true)
        XCTAssertEqual(rendered.attribute(.link, at: 0, effectiveRange: nil) as? String, "https://en.wikipedia.org/wiki/Swift_(programming_language)")
        XCTAssertNil(rendered.attribute(.link, at: rendered.length - 1, effectiveRange: nil))
    }

    func testJSONHTTPClientCancelCompletesOnce() throws {
        let done = expectation(description: "json client cancelled once")
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [MockURLProtocol.self]
        MockURLProtocol.handler = { _, _, _ in }
        let client = JSONHTTPClient()
        let req = try JSONHTTPClient.request(url: URL(string: "https://mock.invalid/models")!, key: "  mock  ")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer mock")
        client.start(req, configuration: config) { result in
            guard case .failure(let error) = result else { return XCTFail("Expected cancellation") }
            XCTAssertEqual((error as? URLError)?.code, .cancelled)
            done.fulfill()
        }
        client.cancel(); client.cancel()
        wait(for: [done], timeout: 3)
    }

    func testAdaptiveThemeContrastAndCredentialAvailabilityState() throws {
        func luminance(_ color: UIColor, style: UIUserInterfaceStyle) -> CGFloat {
            let resolved = color.resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            XCTAssertTrue(resolved.getRed(&r, green: &g, blue: &b, alpha: &a))
            return 0.2126 * r + 0.7152 * g + 0.0722 * b
        }
        XCTAssertGreaterThan(luminance(UIColor(Theme.accent), style: .dark), luminance(UIColor(Theme.accent), style: .light))
        for style in [UIUserInterfaceStyle.light, .dark] {
            XCTAssertNotEqual(UIColor(Theme.codeBackground).resolvedColor(with: UITraitCollection(userInterfaceStyle: style)),
                              UIColor(Theme.userBubble).resolvedColor(with: UITraitCollection(userInterfaceStyle: style)))
            XCTAssertNotEqual(UIColor(Theme.codeBackground).resolvedColor(with: UITraitCollection(userInterfaceStyle: style)),
                              UIColor(Theme.card).resolvedColor(with: UITraitCollection(userInterfaceStyle: style)))
        }

        let db = RecordingDatabase()
        var p = Provider.deepSeek; p.baseURL = "https://mock.invalid"; p.apiKeyReference = UUID().uuidString
        defer { try? KeychainStore.delete(p.apiKeyReference) }
        try db.save([p], key: "providers.v1")
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [MockURLProtocol.self]
        MockURLProtocol.handler = { req, client, proto in
            client.urlProtocol(proto, didReceive: HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client.urlProtocolDidFinishLoading(proto)
        }
        let store = AppStore(database: db, modelConfiguration: { config })
        XCTAssertFalse(store.hasConfiguredCredential)
        try store.saveProvider(p, newKey: "mock-key")
        XCTAssertTrue(store.hasConfiguredCredential)
        store.cancelModelRefresh(p.id)
        try store.saveProvider(p, newKey: nil, deleteKey: true)
        XCTAssertFalse(store.hasConfiguredCredential)
    }

    // MARK: - Deep Audit Regressions

    func testModelDiscoveryHandlesNullAndFalseFlagsSafely() throws {
        let json = """
        {"data":[
            {"id":"plain-model","input_modalities":null,"reasoning_fixed_effort":null,"reasoning_can_disable":false,"always_reasoning":false},
            {"id":"deepseek-flash","input_modalities":null,"reasoning_can_disable":null}
        ]}
        """
        let parsed = try ModelDiscovery.parse(Data(json.utf8), provider: .deepSeek)
        let plain = try XCTUnwrap(parsed.first(where: { $0.id == "plain-model" }))
        XCTAssertNil(plain.discovered.vision)
        XCTAssertNil(plain.discovered.thinking)
        let flash = try XCTUnwrap(parsed.first(where: { $0.id == "deepseek-flash" }))
        XCTAssertEqual(flash.discovered.vision, true)
    }

    func testSSEIgnoresEmptyKeepalivesDecodesNumericErrorCodeAndFlushesOnContentFilter() throws {
        var parser = SSEParser()
        let events = try parser.feed(Data("data:\n\ndata: \n\ndata: {\"choices\":[{\"delta\":{\"content\":\"ok\"}}]}\n\ndata: [DONE]\n\n".utf8))
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(events.last, "[DONE]")

        XCTAssertThrowsError(try ChatEnvelope.decode(Data("{\"error\":{\"message\":\"rate limited\",\"code\":429}}".utf8))) { error in
            XCTAssertTrue(error.localizedDescription.contains("rate limited"))
        }

        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [MockURLProtocol.self]
        MockURLProtocol.handler = { req, client, proto in
            client.urlProtocol(proto, didReceive: HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
            client.urlProtocol(proto, didLoad: Data("{\"choices\":[{\"message\":{\"content\":\"partial safe text\"},\"finish_reason\":\"content_filter\"}]}".utf8))
            client.urlProtocolDidFinishLoading(proto)
        }
        let done = expectation(description: "non-streaming content filter flushes partial content")
        var flushed = ""
        let transport = ChatTransport()
        transport.start(request: URLRequest(url: URL(string: "https://mock.invalid")!), stream: false, configuration: config, onUpdate: { snapshot in
            flushed = snapshot.content
        }) { result in
            if case .success = result { XCTFail("Expected content_filter failure") }
            XCTAssertEqual(flushed, "partial safe text")
            done.fulfill()
        }
        wait(for: [done], timeout: 3)
    }

    func testContextCompressionGuardsFullStrategyNoPendingLoopAndPreservesGreeting() throws {
        let card = try CharacterCardParser.json(CharacterCardTests.fixture())
        var c = Conversation(providerID: Provider.deepSeek.id)
        let greeting = Message(role: .assistant, content: "开场白：港口夜色。")
        c.character = CharacterBinding(characterID: card.id, snapshot: card, greetingMessageID: greeting.id)
        c.messages = [greeting]
        for i in 0..<4 {
            c.messages += [Message(role: .user, content: "Q\(i) " + String(repeating: "文", count: 400)), Message(role: .assistant, content: "A\(i)")]
        }
        c.messages.append(Message(role: .user, content: "latest"))
        c.options.context.inputBudget = 2048; c.options.context.outputBudget = 256
        c.options.context.autoCompress = true; c.options.context.recentTurns = 1

        c.options.context.strategy = .full
        XCTAssertFalse(ContextManager.shouldCompress(provider: .deepSeek, conversation: c, settings: AppSettings(), tools: false))

        c.options.context.strategy = .automatic
        XCTAssertTrue(ContextManager.shouldCompress(provider: .deepSeek, conversation: c, settings: AppSettings(), tools: false))
        let input = try ContextManager.compressionInput(conversation: c, provider: .deepSeek)
        XCTAssertTrue(input.text.contains("开场白：港口夜色。"))
        XCTAssertTrue(input.coveredMessageIDs.contains(greeting.id))

        let summary = SummaryVersion(text: "{}", coveredMessageIDs: input.coveredMessageIDs, providerID: Provider.deepSeek.id, modelID: "deepseek-flash")
        c.summaries = [summary]; c.activeSummaryID = summary.id
        // Even if remaining recent turns are large, no pending older turns means shouldCompress must be false.
        c.messages[c.messages.count - 1].content = String(repeating: "长", count: 900)
        XCTAssertFalse(ContextManager.shouldCompress(provider: .deepSeek, conversation: c, settings: AppSettings(), tools: false))
    }

    func testSelectiveLoreEmptySecondaryKeysUnpaddedPNGAndURLHardening() throws {
        let rawObj: [String: Any] = [
            "spec": "chara_card_v2", "spec_version": "2.0",
            "data": [
                "name": "艾琳", "description": "旅者", "personality": "冷静", "scenario": "港口",
                "first_mes": "你好", "mes_example": "",
                "character_book": [
                    "entries": [[
                        "keys": ["灯塔"], "secondary_keys": [], "selective": true, "enabled": true,
                        "constant": false, "content": "灯塔建于百年前。", "insertion_order": 1
                    ]]
                ]
            ]
        ]
        let raw = try JSONSerialization.data(withJSONObject: rawObj, options: [.sortedKeys])
        let unpadded = raw.base64EncodedString().trimmingCharacters(in: CharacterSet(charactersIn: "="))
        let png = CharacterCardTests.embedded([CharacterCardTests.chunk("tEXt", Data("chara\0".utf8) + Data(unpadded.utf8))])
        let imported = try CharacterCardParser.parse(png)
        let active = CharacterPrompt.activated(imported.record, messages: [Message(role: .user, content: "灯塔在哪")])
        XCTAssertEqual(active.ids, [0])

        XCTAssertNil(ToolPolicy.publicURL("http://0x7f.0.0.1/admin"))
        XCTAssertNil(ToolPolicy.publicURL("http://2130706433/"))
        XCTAssertThrowsError(try Endpoint.url("http://010.8.8.8", path: "/v1/models", allowLANHTTP: true))

        var options = ConversationOptions(); options.toolsEnabled = true; options.dateTool = true
        let executor = BuiltInToolExecutor(options: options, search: nil, count: 5)
        let done = expectation(description: "empty args current_time succeeds")
        _ = executor.execute(ToolCall(id: "t1", function: .init(name: "current_time", arguments: ""))) { record in
            XCTAssertFalse(record.failed)
            done.fulfill()
        }
        wait(for: [done], timeout: 2)
    }

    func testSelectModelDisablesAutoSearchEditValidatesAndWarmLaunchWritesZeroShards() throws {
        let db = try LocalDatabase(inMemory: true)
        let toolProvider = Provider.deepSeek
        var plainModel = ModelRecord(id: "plain-no-tools", name: "Plain")
        plainModel.discovered.tools = false; plainModel.manual = true
        var toolModel = ModelRecord(id: "deepseek-flash", name: "Flash")
        toolModel.discovered.tools = true
        try db.save([toolProvider], key: "providers.v1")
        try db.save([ModelCatalog(id: toolProvider.id, models: [toolModel, plainModel])], key: "catalogs.v2")
        let initial = [Conversation(title: "Saved", providerID: toolProvider.id, messages: [
            Message(role: .user, content: "first"), Message(role: .assistant, content: "reply")
        ])]
        try db.save(initial, key: "conversations.v1")

        let store = AppStore(database: db)
        flush(store)
        // Warm restart on already-sharded DB must write 0 conversation shards.
        let warm = AppStore(database: db)
        flush(warm)
        XCTAssertEqual(db.lastWrittenConversationShardCount, 0)

        warm.setSearchMode(.automatic)
        XCTAssertEqual(warm.current?.options.searchMode, .automatic)
        warm.selectModel(providerID: toolProvider.id, modelID: "plain-no-tools")
        XCTAssertEqual(warm.current?.options.searchMode, .off)

        // Without API key in Keychain, editAndResend/regenerate must NOT delete existing history.
        let userID = try XCTUnwrap(warm.messages.first?.id)
        let assistantID = try XCTUnwrap(warm.messages.last?.id)
        warm.editAndResend(userID, text: "edited")
        XCTAssertEqual(warm.messages.count, 2)
        XCTAssertEqual(warm.messages.first?.content, "first")
        warm.regenerate(from: assistantID)
        XCTAssertEqual(warm.messages.count, 2)
    }
}
