import Foundation
import Combine
import UIKit

/// All published state is mutated on main; database work runs serially off main.
final class AppStore: ObservableObject {
    @Published private(set) var conversations: [Conversation] = [] { didSet { dirtyRecords.insert(.conversations) } }
    @Published private(set) var characters: [CharacterRecord] = [] { didSet { dirtyRecords.insert(.characters) } }
    @Published private(set) var providers: [Provider] = [] { didSet { dirtyRecords.insert(.providers); modelListCache.invalidate() } }
    @Published private(set) var settings = AppSettings() { didSet { dirtyRecords.insert(.settings) } }
    @Published private(set) var selectedID: UUID?
    @Published private(set) var isGenerating = false
    @Published private(set) var renderRevision = 0
    @Published private(set) var catalogs: [ModelCatalog] = [] { didSet { dirtyRecords.insert(.catalogs); modelListCache.invalidate() } }
    @Published private(set) var refreshingModels: Set<UUID> = []
    @Published private(set) var modelIssues: [UUID: ModelDiscoveryIssue] = [:]
    var modelErrors: [UUID: String] { modelIssues.mapValues(\.message) }
    @Published private(set) var searchCredentialAvailable = false
    @Published private(set) var hasConfiguredCredential = false
    @Published private(set) var generationStatus = ""
    @Published var notice: String?
    let chat = ChatPresentation()
    let composer = ComposerState()
    @Published private(set) var provider: Provider?
    var providerName: String { providers.first { $0.id == current?.providerID }?.name ?? "选择服务商" }
    var selectedModelLabel: String {
        let id = current?.options.modelID ?? providers.first { $0.id == current?.providerID }?.modelID ?? ""
        return id.isEmpty ? "选择模型" : id
    }
    private enum RecordKey: String, CaseIterable {
        case conversations = "conversations.v1", providers = "providers.v1", settings = "settings.v1", catalogs = "catalogs.v2", characters = "characters.v1"
        case selection = "selectedConversation.v1"
    }
    private var dirtyRecords = Set(RecordKey.allCases)
    private var dirtyConversationIDs: Set<UUID> = []
    private var deletedConversationIDs: Set<UUID> = []
    private var database: RecordDatabase?
    private let modelListCache = ModelListCache()
    private let disk = DispatchQueue(label: "app.akichat.persistence", qos: .utility)
    private var run: ChatRun?
    private var compression: Cancellable?
    private var modelRequests: [UUID: JSONHTTPClient] = [:]
    private var modelOperations: [UUID: BlockOperation] = [:]
    // A missing catalog entry alone is not evidence of deletion. Forget this
    // evidence on restart, when the provider is removed, or on rediscovery.
    private var deletedModelIDs: [UUID: Set<String>] = [:]
    private var catalogVersions: [UUID: Int] = [:]
    private let catalogWorker: CatalogWorker
    private let modelConfiguration: () -> URLSessionConfiguration
    private let searchFactory: (String) -> SearchProviderService
    private let senderFactory: () -> ChatRequestSending
    private var generationID: UUID?
    // Until a retry has new text, keep the prior answer in storage and exports.
    private var retryAnswerID: UUID?
    private var saveWork: DispatchWorkItem?
    private var lastCheckpoint = Date.distantPast
    private var lifecycle: AnyCancellable?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    var current: Conversation? { conversations.first { $0.id == selectedID } }
    private func resolveProvider() {
        guard let base = providers.first(where: { $0.id == current?.providerID }) else { provider = nil; return }
        let id = current?.options.modelID ?? base.modelID
        if let matched = models(for: base.id).first(where: { $0.id == id }) {
            provider = matched.apply(to: base).effectiveProfile
        } else if !id.isEmpty && id == base.modelID {
            provider = base.effectiveProfile
        } else {
            provider = nil
        }
    }
    var messages: [Message] { current?.messages ?? [] }
    var draft: String { composer.text }
    var draftImages: [Attachment] { composer.images }
    var thinking: Bool { current?.thinking ?? true }
    var effort: ReasoningEffort { current?.effort ?? .high }
    init(database suppliedDatabase: RecordDatabase? = nil, modelConfiguration: @escaping () -> URLSessionConfiguration = { .ephemeral }, senderFactory: @escaping () -> ChatRequestSending = { ChatTransport() }, searchFactory: @escaping (String) -> SearchProviderService = { DeepSeekSearchService(key: $0) }, catalogWorker: CatalogWorker = CatalogWorker()) {
        self.modelConfiguration = modelConfiguration; self.senderFactory = senderFactory; self.searchFactory = searchFactory; self.catalogWorker = catalogWorker
        do {
            let db: RecordDatabase
            if let supplied = suppliedDatabase { db = supplied }
            else {
            #if DEBUG
                db = try Self.uiFixtureDatabase() ?? LocalDatabase()
            #else
                db = try LocalDatabase()
            #endif
            }
            // Decode everything before enabling writes; never overwrite an unreadable store.
            let loadedProviders = try db.load("providers.v1", as: [Provider].self)
            let normalizedProviders = (loadedProviders ?? [.deepSeek, .openAI]).map { ProviderNaming.normalize($0).migratedProtocol() }
            providers = normalizedProviders
            let loadedCatalogs = try db.load("catalogs.v2", as: [ModelCatalog].self)
            catalogs = loadedCatalogs ?? []
            let loadedCharacters = try db.load("characters.v1", as: [CharacterRecord].self)
            characters = loadedCharacters ?? []
            let loadedSettings = try db.load("settings.v1", as: AppSettings.self)
            settings = loadedSettings ?? AppSettings()
            var settingsChanged = loadedSettings == nil
            if settings.advanced == nil { settings.options = settings.options; settingsChanged = true }
            // Snapshot the former shared consent once; summary changes must never re-authorize search.
            if settings.options.searchConsent == nil { settings.options.searchConsent = settings.options.externalConsent; settingsChanged = true }
            let loadedConversations = try db.loadConversations()
            conversations = loadedConversations ?? []
            for i in conversations.indices {
                for j in conversations[i].messages.indices where conversations[i].messages[j].state == .generating {
                    conversations[i].messages[j].state = .stopped
                    dirtyConversationIDs.insert(conversations[i].id)
                }
            }
            dirtyRecords = []
            if loadedProviders == nil || loadedProviders != normalizedProviders { dirtyRecords.insert(.providers) }
            if loadedCatalogs == nil { dirtyRecords.insert(.catalogs) }
            if loadedCharacters == nil { dirtyRecords.insert(.characters) }
            if settingsChanged { dirtyRecords.insert(.settings) }
            // Keep .conversations dirty so legacy unsharded stores migrate once; already-sharded stores with empty dirtyIDs no-op.
            dirtyRecords.insert(.conversations)
            database = db
            if providers.isEmpty { providers = [.deepSeek] }
            // Selection is a local hint. A missing, stale or unreadable hint must
            // never prevent loading the conversations themselves.
            let savedID = try? db.load(RecordKey.selection.rawValue, as: UUID.self)
            if let id = savedID, conversations.contains(where: { $0.id == id }) {
                selectedID = id
            } else {
                selectedID = conversations.sorted { $0.updatedAt > $1.updatedAt }.first?.id
            }
            if conversations.isEmpty { newConversation() }
        } catch {
            notice = "本地数据读取失败，已暂停持久化以保护原记录。请导出当前内容后重新启动。\n\(error.localizedDescription)"
            providers = [.deepSeek]; conversations = [Conversation(providerID: providers[0].id)]; selectedID = conversations[0].id
        }
        composer.load(current); chat.select(selectedID, messages: messages); resolveProvider(); refreshSearchCredential()
        lifecycle = NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification).sink { [weak self] _ in
            guard let self = self else { return }
            self.endBackgroundTask()
            self.backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Save conversation") { [weak self] in self?.endBackgroundTask() }
            self.stop(); self.flushPersistence { [weak self] in self?.endBackgroundTask() }
        }
        if !dirtyRecords.isEmpty { persist() }
    }
    private func endBackgroundTask() {
        if backgroundTask != .invalid { UIApplication.shared.endBackgroundTask(backgroundTask); backgroundTask = .invalid }
    }
    private func mutate(messagesChanged: Bool = true, _ action: (inout Conversation) -> Void) {
        guard let i = conversations.firstIndex(where: { $0.id == selectedID }) else { return }
        let oldProvider = conversations[i].providerID, oldModel = conversations[i].options.modelID
        action(&conversations[i]); dirtyConversationIDs.insert(conversations[i].id); renderRevision += 1
        if messagesChanged { chat.reconcile(conversations[i].messages) }
        if conversations[i].providerID != oldProvider || conversations[i].options.modelID != oldModel { resolveProvider() }
    }
    func setDraft(_ value: String) {
        composer.text = value; dirtyRecords.insert(.conversations)
        if let id = selectedID { dirtyConversationIDs.insert(id) }
        persist()
    }
    func applySuggestion(_ prompt: String) {
        let prefix = prompt + "\n\n"
        guard draft != prompt, !draft.hasPrefix(prefix) else { return }
        setDraft(draft.isEmpty ? prompt : prefix + draft)
    }
    private func commitDraft() {
        guard let i = conversations.firstIndex(where: { $0.id == selectedID }),
              conversations[i].draft != composer.text || conversations[i].draftImages != composer.images else { return }
        conversations[i].draft = composer.text; conversations[i].draftImages = composer.images
        dirtyConversationIDs.insert(conversations[i].id)
    }
    func exportConversations() -> [Conversation] {
        var snapshot = conversations
        if let index = snapshot.firstIndex(where: { $0.id == selectedID }) {
            snapshot[index].draft = composer.text
            snapshot[index].draftImages = composer.images
            // The persisted checkpoint can lag the visible stream by two seconds.
            if let live = run?.conversation, live.id == selectedID, !awaitingReplacement(live.messages) {
                snapshot[index].messages = live.messages
            }
        }
        return snapshot
    }
    private func loadSelection() {
        dirtyRecords.insert(.selection)
        composer.load(current); chat.select(selectedID, messages: messages); resolveProvider()
    }
    func setThinking(_ value: Bool) {
        guard !isGenerating, let p = provider, p.supportsThinking, value || ThinkingPolicy.canDisable(p) else { return }
        mutate(messagesChanged: false) { $0.thinking = value }; persist()
    }
    func setEffort(_ value: ReasoningEffort) { guard !isGenerating else { return }; mutate(messagesChanged: false) { $0.effort = value }; persist() }
    func setReasoningLevel(_ value: String) {
        guard !isGenerating, let p = provider, p.supportsThinking, value == "default" || ThinkingPolicy.levels(p).contains(value) else { return }
        mutate(messagesChanged: false) { $0.options.hubReasoningEffort = value }; persist()
    }
    func setSearchMode(_ value: SearchMode) {
        guard !isGenerating else { return }
        guard value != .automatic || provider?.options.supportsTools == true else { return }
        mutate(messagesChanged: false) {
            $0.options.searchMode = value
            if value != .off { $0.options.prefixEnabled = false }
        }; persist()
    }
    var searchReady: Bool {
        guard let options = current?.options, options.searchMode != .off,
              options.searchTool, searchConsent, searchCredentialAvailable,
              let provider = provider else { return false }
        return options.searchMode != .automatic || provider.options.supportsTools
    }
    var searchConsent: Bool { settings.options.searchConsent ?? settings.options.externalConsent }
    var searchProviders: [Provider] {
        providers.filter {
            let trimmed = $0.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard $0.kind == .deepSeek, $0.wire == .chat, let url = URL(string: trimmed) else { return false }
            return url.scheme?.lowercased() == "https" && url.host?.lowercased() == "api.deepseek.com"
        }
    }
    var searchProvider: Provider? {
        if let id = settings.options.searchProviderID { return searchProviders.first { $0.id == id } }
        return searchProviders.first
    }
    private func refreshSearchCredential() {
        let ready = searchProvider.map { !((try? KeychainStore.read($0.apiKeyReference)) ?? "").isEmpty } ?? false
        if searchCredentialAvailable != ready { searchCredentialAvailable = ready }
        let anyKey = providers.contains { !((try? KeychainStore.read($0.apiKeyReference)) ?? "").isEmpty }
        if hasConfiguredCredential != anyKey { hasConfiguredCredential = anyKey }
    }
    func selectSearchProvider(_ id: UUID?) {
        guard !isGenerating else { return }
        updateGlobalOption(\.searchProviderID, id); refreshSearchCredential()
    }
    func saveSearchCredential(name: String, key: String) throws {
        guard !isGenerating else { throw AppError.validation("请先停止生成，再修改搜索来源。") }
        var p = Provider.deepSeek; p.id = UUID(); p.apiKeyReference = UUID().uuidString
        p.name = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "DeepSeek 搜索" : name
        try saveProvider(p, newKey: key)
        selectSearchProvider(p.id)
    }
    func updateConversationOption<T>(_ path: WritableKeyPath<ConversationOptions, T>, _ value: T) { mutate(messagesChanged: false) { $0.options[keyPath: path] = value }; persist() }
    func updateGlobalOption<T>(_ path: WritableKeyPath<GlobalOptions, T>, _ value: T) { settings.options[keyPath: path] = value; persist() }
    var contextPlan: ContextPlan? {
        guard let p = provider, let c = current else { return nil }
        return try? ContextManager.plan(provider: p, conversation: c, settings: settings, tools: (c.options.toolsEnabled || c.options.searchMode != .off) && p.options.supportsTools)
    }
    var effectivePrompt: String {
        guard let p = provider, let c = current else { return "" }
        return PromptResolver.effective(provider: p, conversation: c, settings: settings)
    }
    func updateSetting<T>(_ path: WritableKeyPath<AppSettings, T>, _ value: T) { settings[keyPath: path] = value; persist() }
    func newConversation() {
        stop(); commitDraft()
        guard let p = providers.first else { return }
        let selected = provider
        var c = Conversation(providerID: selected?.id ?? p.id)
        if let modelID = selected?.modelID { c.options.modelID = modelID }
        conversations.insert(c, at: 0); dirtyConversationIDs.insert(c.id); selectedID = c.id; loadSelection(); renderRevision += 1; persist(immediate: true)
    }
    private func hasCharacterCapacity(_ value: CharacterRecord) -> Bool {
        var bytes: Int = value.storageBytes
        for card in characters { bytes += card.storageBytes }
        return characters.count < 128 && bytes <= 32 * 1024 * 1024
    }
    func saveCharacter(_ imported: CharacterImport, completion: @escaping (Result<UUID, Error>) -> Void) {
        guard database != nil else { completion(.failure(AppError.storage("数据库不可用，未保存角色"))); return }
        guard hasCharacterCapacity(imported.record) else { completion(.failure(CharacterImportError.limit("角色库最多128张、设定与缩略图合计32 MiB"))); return }
        disk.async(qos: .userInitiated) { [weak self] in
            let result: Result<CharacterRecord, Error> = Result {
                try CharacterCardParser.validate(imported.record)
                var value: CharacterRecord = imported.record
                if let png = imported.originalPNG { try CharacterAssetStore.save(png, id: value.id); value.originalPNGAssetID = value.id }
                return value
            }
            DispatchQueue.main.async { self?.acceptCharacter(result, completion: completion) }
        }
    }
    private func acceptCharacter(_ result: Result<CharacterRecord, Error>, completion: (Result<UUID, Error>) -> Void) {
        do {
            let value: CharacterRecord = try result.get()
            guard hasCharacterCapacity(value), !characters.contains(where: { $0.id == value.id }) else {
                if let assetID = value.originalPNGAssetID { disk.async { CharacterAssetStore.delete(id: assetID) } }
                throw CharacterImportError.limit("角色数量、容量超限或已保存")
            }
            characters.append(value); persist(immediate: true); completion(.success(value.id))
        } catch { completion(.failure(error)) }
    }
    private func hasRoleSnapshotCapacity(_ additions: [CharacterRecord]) -> Bool {
        var bytes: Int = 0
        for c in conversations { bytes += c.character?.snapshot.storageBytes ?? 0 }
        for card in additions { bytes += card.storageBytes }
        return bytes <= 64 * 1024 * 1024
    }
    private func deleteCharacterAssetIfUnreferenced(_ assetID: UUID?) {
        guard let assetID = assetID else { return }
        let inLibrary = characters.contains { $0.originalPNGAssetID == assetID }
        let inChats = conversations.contains { $0.character?.snapshot.originalPNGAssetID == assetID }
        if !inLibrary && !inChats { disk.async { CharacterAssetStore.delete(id: assetID) } }
    }
    func deleteCharacter(_ id: UUID) {
        let removedAsset = characters.first(where: { $0.id == id })?.originalPNGAssetID
        characters.removeAll { $0.id == id }
        deleteCharacterAssetIfUnreferenced(removedAsset)
        persist(immediate: true)
    }
    func newCharacterConversation(_ card: CharacterRecord, greeting: Int, providerID: UUID, modelID: String) throws {
        guard !isGenerating else { throw AppError.validation("请先停止生成，再创建角色对话。") }
        try CharacterCardParser.validate(card)
        guard hasRoleSnapshotCapacity([card]) else { throw CharacterImportError.limit("角色会话快照合计最多64 MiB，请先导出并清理不再需要的旧角色会话。") }
        guard providers.contains(where: { $0.id == providerID }), models(for: providerID).contains(where: { $0.id == modelID }) else { throw AppError.validation("请先选择一个已配置的真实模型。") }
        let greetings = [card.fields.firstMessage] + card.fields.alternateGreetings
        guard greetings.indices.contains(greeting) else { throw CharacterImportError.invalid }
        commitDraft()
        var c = Conversation(title: card.fields.name, providerID: providerID)
        c.options.modelID = modelID
        let text = CharacterPrompt.render(greetings[greeting], character: card.fields.name, user: CharacterPrompt.userName(settings))
        guard !text.contains(CharacterPrompt.limitMarker) else { throw CharacterImportError.limit("开场白变量展开过大") }
        let message = text.isEmpty ? nil : Message(role: .assistant, content: text)
        if let message = message { c.messages = [message] }
        c.character = CharacterBinding(characterID: card.id, snapshot: card, greetingMessageID: message?.id)
        conversations.insert(c, at: 0); dirtyConversationIDs.insert(c.id); selectedID = c.id; loadSelection(); renderRevision += 1; persist(immediate: true)
    }
    func forkConversation(_ sourceID: UUID, through messageID: UUID) {
        // Long-press menus can outlive the row or session that presented them.
        guard !isGenerating, let source = current, source.id == sourceID,
              let fork = source.fork(through: messageID) else { return }
        if let card = fork.character?.snapshot, !hasRoleSnapshotCapacity([card]) {
            notice = "角色快照容量已满，请先备份并清理旧角色会话。"
            return
        }
        commitDraft()
        conversations.insert(fork, at: 0)
        dirtyConversationIDs.insert(fork.id)
        selectedID = fork.id
        loadSelection()
        renderRevision += 1
        persist(immediate: true)
    }

    func selectConversation(_ id: UUID, scrollTo messageID: UUID? = nil) {
        guard conversations.contains(where: { $0.id == id }) else { return }
        if id != selectedID {
            stop(); commitDraft(); selectedID = id; loadSelection(); renderRevision += 1; persist(immediate: true)
        }
        if let messageID = messageID { chat.requestMessage(messageID) }
    }
    func selectProvider(_ id: UUID) { guard !isGenerating else { return }; mutate(messagesChanged: false) { $0.providerID = id; $0.options.modelID = nil }; persist() }
    func selectModel(providerID: UUID, modelID: String) {
        guard !isGenerating, let base = providers.first(where: { $0.id == providerID }), let model = models(for: providerID).first(where: { $0.id == modelID }) else { return }
        // Tapping the already pinned model only dismisses the sheet. Do not
        // reset its context calibration or rewrite the conversation shard.
        let resolved = model.apply(to: base)
        if let c = current, c.providerID == providerID, c.options.modelID == modelID,
           resolved.options.supportsTools || (!c.options.toolsEnabled && c.options.searchMode != .automatic) { return }
        var disabledAutoSearch = false
        mutate(messagesChanged: false) {
            if $0.providerID != providerID || ($0.options.modelID ?? base.modelID) != modelID {
                $0.options.context.calibration = nil
                // nil falls back to the legacy effort. Use the picker's explicit model default.
                $0.options.hubReasoningEffort = "default"
            }
            $0.providerID = providerID; $0.options.modelID = modelID
            if !resolved.options.supportsTools {
                $0.options.toolsEnabled = false
                if $0.options.searchMode == .automatic {
                    $0.options.searchMode = .off
                    disabledAutoSearch = true
                }
            }
        }
        if !resolved.supportsVision && !draftImages.isEmpty {
            notice = "附件已保留，当前模型不支持图片；请移除附件或切换支持图片的模型。"
        } else if disabledAutoSearch {
            notice = "当前模型不支持自动工具搜索，已关闭自动联网；如需联网可在联网面板切换为“每次搜索”。"
        }
        persist()
    }
    func models(for providerID: UUID) -> [ModelRecord] {
        if let catalog = catalogs.first(where: { $0.id == providerID }), !catalog.models.isEmpty { return catalog.models }
        guard let p = providers.first(where: { $0.id == providerID }), !p.modelID.isEmpty else { return [] }
        var m = ModelRecord(id: p.modelID, name: p.displayName)
        m.discovered = ModelCapabilities(vision: p.supportsVision, thinking: p.supportsThinking, tools: p.options.supportsTools, streaming: p.supportsStreaming, systemPrompt: p.options.supportsSystem, prefix: p.options.supportsPrefix)
        return [m]
    }
    func filteredModels(for id: UUID, query: String, favoritesOnly: Bool = false) -> [ModelRecord] {
        modelListCache.models(for: id, source: { self.models(for: id) }, query: query, favoritesOnly: favoritesOnly)
    }
    // nil updates by ID (e.g. favorites). The editor passes "" for a new record.
    @discardableResult
    func saveModel(_ model: ModelRecord, providerID: UUID, replacingID: String? = nil) -> Bool {
        var catalog = catalogs.first(where: { $0.id == providerID }) ?? ModelCatalog(id: providerID, models: models(for: providerID))
        let existing = catalog.models.firstIndex { $0.id == model.id }
        if let original = replacingID, original != model.id, existing != nil { return false }
        if let oldID = replacingID, !oldID.isEmpty, oldID != model.id,
           let oldIndex = catalog.models.firstIndex(where: { $0.id == oldID }) {
            catalog.models[oldIndex] = model
            if let pIndex = providers.firstIndex(where: { $0.id == providerID }), providers[pIndex].modelID == oldID {
                providers[pIndex].modelID = model.id; providers[pIndex].displayName = model.name
            }
            for i in conversations.indices {
                var changed = false
                if conversations[i].providerID == providerID && conversations[i].options.modelID == oldID {
                    conversations[i].options.modelID = model.id; changed = true
                }
                if conversations[i].options.context.summaryProviderID == providerID && conversations[i].options.context.summaryModelID == oldID {
                    conversations[i].options.context.summaryModelID = model.id; changed = true
                }
                if changed { dirtyConversationIDs.insert(conversations[i].id) }
            }
        } else if let index = existing {
            catalog.models[index] = model
        } else {
            catalog.models.append(model)
        }
        replaceCatalog(catalog)
        return true
    }
    func deleteModel(_ id: String, providerID: UUID) {
        guard let pIndex = providers.firstIndex(where: { $0.id == providerID }),
              var c = catalogs.first(where: { $0.id == providerID }),
              c.models.first(where: { $0.id == id })?.manual == true else { return }
        deletedModelIDs[providerID, default: []].insert(id)
        c.models.removeAll { $0.id == id }
        let previousDefault = providers[pIndex].modelID
        if previousDefault == id {
            providers[pIndex].modelID = c.models.first?.id ?? ""
            providers[pIndex].displayName = c.models.first?.name ?? ""
        }
        let currentDefault = providers[pIndex].modelID
        let fallback = currentDefault.isEmpty ? c.models.first?.id : currentDefault
        for i in conversations.indices {
            var changed = false
            let pin = conversations[i].options.modelID
            if conversations[i].providerID == providerID && (pin ?? previousDefault) == id {
                // Preserve inheritance for older conversations without a pin.
                if pin != nil { conversations[i].options.modelID = fallback }
                conversations[i].options.context.calibration = nil
                conversations[i].options.hubReasoningEffort = "default"
                changed = true
            }
            if conversations[i].options.context.summaryProviderID == providerID && conversations[i].options.context.summaryModelID == id {
                conversations[i].options.context.summaryModelID = nil; changed = true
            }
            if changed { dirtyConversationIDs.insert(conversations[i].id) }
        }
        replaceCatalog(c)
    }
    private func replaceCatalog(_ value: ModelCatalog) {
        deletedModelIDs[value.id]?.subtract(value.models.map(\.id))
        catalogVersions[value.id, default: 0] += 1
        if let i = catalogs.firstIndex(where: { $0.id == value.id }) { catalogs[i] = value } else { catalogs.append(value) }
        resolveProvider(); persist(immediate: true)
    }
    func cancelModelRefresh(_ id: UUID) {
        modelRequests.removeValue(forKey: id)?.cancel()
        modelOperations.removeValue(forKey: id)?.cancel()
        refreshingModels.remove(id)
    }
    private func finishModelRefresh(_ id: UUID, client: JSONHTTPClient, error: Error? = nil) {
        guard modelRequests[id] === client else { return }
        modelRequests[id] = nil; modelOperations[id] = nil; refreshingModels.remove(id)
        if let error = error { modelIssues[id] = ModelDiscoveryIssue(error) }
    }
    private func mergeFetchedModels(_ fetched: [ModelRecord], id: UUID, client: JSONHTTPClient, attempt: Int = 0) {
        guard modelRequests[id] === client else { return }
        let cached = models(for: id), version = catalogVersions[id, default: 0]
        modelOperations[id] = catalogWorker.submit({ ModelDiscovery.merge(fetched, cached: cached) }) { [weak self] merged in
            guard let self = self, self.modelRequests[id] === client else { return }
            if self.catalogVersions[id, default: 0] != version {
                guard attempt < 3 else {
                    self.finishModelRefresh(id, client: client, error: AppError.validation("本地模型配置持续变化，已保留当前配置；请稍后重试刷新。")); return
                }
                self.mergeFetchedModels(fetched, id: id, client: client, attempt: attempt + 1)
                return
            }
            self.finishModelRefresh(id, client: client)
            self.replaceCatalog(ModelCatalog(id: id, models: merged, syncedAt: Date()))
        }
    }
    func refreshModels(_ id: UUID, onlyIfNeeded: Bool = false) {
        guard let p = providers.first(where: { $0.id == id }), !refreshingModels.contains(id) else { return }
        if onlyIfNeeded && (catalogs.first(where: { $0.id == id })?.syncedAt != nil || (try? KeychainStore.read(p.apiKeyReference)) == nil) { return }
        do {
            let request = try p.apiRequest(key: KeychainStore.read(p.apiKeyReference) ?? "", models: true)
            let client = JSONHTTPClient(); modelRequests[id] = client; refreshingModels.insert(id); modelIssues[id] = nil
            client.start(request, configuration: modelConfiguration()) { [weak self] result in
                guard let self = self, self.modelRequests[id] === client else { return }
                do {
                    let data = try result.get()
                    self.modelOperations[id] = self.catalogWorker.submit({ Result { try ModelDiscovery.parse(data, provider: p) } }) { [weak self] parsed in
                        guard let self = self, self.modelRequests[id] === client else { return }
                        do {
                            let fetched = try parsed.get()
                            guard !fetched.isEmpty else { throw AppError.validation("模型列表为空，已保留本地配置。") }
                            self.mergeFetchedModels(fetched, id: id, client: client)
                        } catch { self.finishModelRefresh(id, client: client, error: error) }
                    }
                } catch { self.finishModelRefresh(id, client: client, error: error) }
            }
        } catch { modelIssues[id] = ModelDiscoveryIssue(error) }
    }
    func rename(_ id: UUID, title: String) {
        guard let i = conversations.firstIndex(where: { $0.id == id }) else { return }
        let value = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.isEmpty { conversations[i].title = String(value.prefix(100)); dirtyConversationIDs.insert(id); persist() }
    }
    func deleteConversation(_ id: UUID) {
        commitDraft()
        let wasSelected = (id == selectedID)
        let removedAsset = conversations.first(where: { $0.id == id })?.character?.snapshot.originalPNGAssetID
        if wasSelected { stop() }
        conversations.removeAll { $0.id == id }
        deletedConversationIDs.insert(id); dirtyConversationIDs.remove(id)
        deleteCharacterAssetIfUnreferenced(removedAsset)
        if conversations.isEmpty {
            newConversation()
        } else if wasSelected {
            selectedID = conversations.first?.id
            loadSelection()
        }
        persist(immediate: true)
    }
    func clearCurrent() {
        stop()
        mutate {
            $0.messages = []; $0.draft = ""; $0.draftImages = []
            $0.summaries = []; $0.activeSummaryID = nil; $0.updatedAt = Date()
            if $0.character != nil { $0.character?.greetingMessageID = nil }
        }
        composer.load(current); persist(immediate: true)
    }
    func clearAll() {
        stop()
        let removedIDs = conversations.map(\.id)
        let removedAssets = conversations.compactMap { $0.character?.snapshot.originalPNGAssetID }
        conversations = []
        deletedConversationIDs.formUnion(removedIDs)
        dirtyConversationIDs.subtract(removedIDs)
        for assetID in Set(removedAssets) { deleteCharacterAssetIfUnreferenced(assetID) }
        newConversation()
        persist(immediate: true)
    }
    // PHPicker dismisses before its file providers finish loading.
    func addImage(_ image: Attachment, to owner: UUID) {
        guard let index = conversations.firstIndex(where: { $0.id == owner }) else { return }
        let active = selectedID == owner
        let count = active ? draftImages.count : conversations[index].draftImages.count
        guard count < 4 else { notice = "每条消息最多添加 4 张图片"; return }
        if active { composer.images.append(image) }
        else { conversations[index].draftImages.append(image) }
        dirtyRecords.insert(.conversations)
        dirtyConversationIDs.insert(owner)
        persist()
    }
    func removeImage(_ id: UUID) {
        composer.images.removeAll { $0.id == id }; dirtyRecords.insert(.conversations)
        if let selectedID = selectedID { dirtyConversationIDs.insert(selectedID) }
        persist()
    }
    private func validatedSearchKey(for c: Conversation, provider p: Provider) throws -> String? {
        guard c.options.searchMode != .off else { return nil }
        guard c.options.searchMode != .automatic || p.options.supportsTools else { throw AppError.validation("当前模型不支持自动搜索，请在联网面板选择每次消息都搜索，或关闭联网。") }
        guard searchConsent else { throw AppError.validation("请在联网面板同意外部搜索；未发起搜索请求。") }
        guard c.options.searchTool else { throw AppError.validation("请在联网面板开启搜索查询。") }
        guard let source = searchProvider,
              let searchKey = try KeychainStore.read(source.apiKeyReference), !searchKey.isEmpty else { throw AppError.validation("请在联网面板添加 DeepSeek 搜索密钥；聊天模型可使用其他服务商。") }
        return searchKey
    }
    private func validateReadyToSend(hasImages: Bool) throws {
        guard let p = provider, !p.modelID.isEmpty, let c = current else { throw AppError.validation("请先选择模型") }
        _ = try p.apiRequest(key: KeychainStore.read(p.apiKeyReference) ?? "")
        if hasImages && !p.supportsVision { throw AppError.validation("当前模型不支持图片，请切换模型或移除附件。") }
        _ = try validatedSearchKey(for: c, provider: p)
    }
    func send() {
        guard !isGenerating else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !draftImages.isEmpty else { return }
        // Validate configuration before clearing the persisted draft.
        do { try validateReadyToSend(hasImages: !draftImages.isEmpty) }
        catch { notice = error.localizedDescription; return }
        let user = Message(role: .user, content: text, images: draftImages)
        mutate {
            // Empty histories can already have a name from rename, import or a character card.
            if $0.messages.isEmpty, $0.character == nil, $0.title == Conversation.defaultTitle || $0.title.isEmpty {
                $0.title = String((text.isEmpty ? "图片对话" : text).prefix(30))
            }
            $0.messages.append(user); $0.draft = ""; $0.draftImages = []; $0.updatedAt = Date()
        }
        composer.load(current); chat.requestLatest(); beginGeneration()
    }
    @discardableResult
    func editAndResend(_ id: UUID, text: String, confirmedRemoval: Bool = false,
                       onValidationError: ((String) -> Void)? = nil) -> Bool {
        guard confirmedRemoval || !retryWouldRemoveLaterTurns(id) else { return false }
        guard !isGenerating else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let index = messages.firstIndex(where: { $0.id == id && $0.role == .user }) else { return false }
        guard !trimmed.isEmpty || !messages[index].images.isEmpty else { return false }
        do { try validateReadyToSend(hasImages: !messages[index].images.isEmpty) }
        catch {
            if let report = onValidationError { report(error.localizedDescription) }
            else { notice = error.localizedDescription }
            return false
        }
        mutate { c in
            let affected = Set(c.messages[index...].map(\.id))
            c.invalidateSummaries(affecting: affected)
            c.messages[index].content = trimmed
            c.messages.removeSubrange((index + 1)..<c.messages.count)
            c.updatedAt = Date()
        }
        chat.requestLatest(); beginGeneration()
        return true
    }
    func retryWouldRemoveLaterTurns(_ id: UUID) -> Bool {
        let history = messages
        guard let index = history.firstIndex(where: { $0.id == id }) else { return false }
        return history[(index + 1)...].contains { $0.role == .user }
    }
    func regenerate(from id: UUID, confirmedRemoval: Bool = false) {
        guard confirmedRemoval || !retryWouldRemoveLaterTurns(id) else { return }
        guard !isGenerating else { return }
        guard id != current?.character?.greetingMessageID else { notice = "开场白来自角色卡，不需要付费重新生成；可在角色详情中选择开场白创建新对话。"; return }
        guard let index = messages.firstIndex(where: { $0.id == id }),
              let userIndex = messages[...index].lastIndex(where: { $0.role == .user }) else { return }
        do { try validateReadyToSend(hasImages: !messages[userIndex].images.isEmpty) }
        catch { notice = error.localizedDescription; return }
        let answer = messages[index]
        if index == messages.count - 1, index == userIndex + 1, answer.role == .assistant,
           !answer.content.isEmpty || !answer.reasoning.isEmpty,
           current?.activeSummary?.coveredMessageIDs.contains(id) != true {
            retryAnswerID = id
            chat.requestLatest(); beginGeneration()
            return
        }
        mutate { c in
            let removed = Set(c.messages[(userIndex + 1)...].map(\.id))
            c.invalidateSummaries(affecting: removed)
            c.messages.removeSubrange((userIndex + 1)..<c.messages.count)
            c.updatedAt = Date()
        }
        chat.requestLatest(); beginGeneration()
    }
    private var requestConversation: Conversation? {
        guard var c = current else { return nil }
        if let id = retryAnswerID, c.messages.last?.id == id { c.messages.removeLast() }
        return c
    }
    private func awaitingReplacement(_ messages: [Message]) -> Bool {
        guard retryAnswerID != nil else { return false }
        guard let last = messages.last, last.role == .assistant else { return true }
        // Leading whitespace and reasoning can arrive before the first visible token.
        return last.content.allSatisfy(\.isWhitespace) && last.toolCalls?.isEmpty != false
    }
    private func keepPreviousAnswer(after error: Error) {
        if (error as? URLError)?.code != .cancelled {
            let explanation = "重新生成失败，已保留上次回答。\n" + error.localizedDescription
            if let i = messages.indices.last, messages[i].state == .failed {
                mutate { $0.messages[i].error = explanation }
            } else {
                notice = explanation
            }
        }
        retryAnswerID = nil
        chat.reconcile(messages)
    }
    private func beginGeneration() {
        guard let p = provider, let c = requestConversation else { return }
        let token = UUID(); generationID = token; isGenerating = true; lastCheckpoint = Date()
        persist(immediate: true)
        if ContextManager.shouldCompress(provider: p, conversation: c, settings: settings, tools: (c.options.toolsEnabled || c.options.searchMode != .off) && p.options.supportsTools) {
            summarize(token: token, continueChat: true)
        } else { startRun(token: token) }
    }
    private func startRun(token: UUID) {
        guard generationID == token, let p = provider, let c = requestConversation else { return }
        do {
            let key = try KeychainStore.read(p.apiKeyReference) ?? ""
            // Recheck after any asynchronous context compression.
            let search = try validatedSearchKey(for: c, provider: p).map(searchFactory)
            let executor = BuiltInToolExecutor(options: c.options, search: search, count: settings.options.searchCount)
            let run = ChatRun(provider: p, key: key, conversation: c, settings: settings, executor: executor, canSearch: search != nil, searchService: search, searchCount: settings.options.searchCount, senderFactory: senderFactory, update: { [weak self] messages, status in
                guard let self = self, self.generationID == token else { return }
                if self.generationStatus != status { self.generationStatus = status }
                if self.awaitingReplacement(messages) {
                    if let last = messages.last, last.role == .assistant, last.state == .generating,
                       !last.reasoning.isEmpty {
                        self.chat.receive(messages)
                    }
                    return
                }
                if self.retryAnswerID != nil { self.retryAnswerID = nil }
                self.chat.receive(messages)
                if Date().timeIntervalSince(self.lastCheckpoint) >= 2 {
                    self.mutate(messagesChanged: false) { $0.messages = messages; $0.updatedAt = Date() }
                    self.lastCheckpoint = Date(); self.persist(immediate: true)
                }
            }, completion: { [weak self] result in
                guard let self = self, self.generationID == token else { return }
                if case .failure(let error) = result, self.retryAnswerID != nil {
                    self.keepPreviousAnswer(after: error)
                } else if case .success(let messages) = result, self.awaitingReplacement(messages) {
                    // The transport accepts reasoning-only output at the token limit.
                    let error: AppError = messages.last?.finishReason == "length"
                        ? .validation("达到最大输出长度，尚未生成正文。可在设置中提高输出上限。")
                        : .empty
                    self.keepPreviousAnswer(after: error)
                } else if let latest = self.run?.conversation.messages {
                    self.retryAnswerID = nil
                    self.mutate { $0.messages = latest; $0.updatedAt = Date() }
                }
                if case .success(let messages) = result, let actual = messages.last?.usage?.prompt_tokens,
                   let estimate = self.run?.lastPromptEstimate, estimate > 0 {
                    self.mutate(messagesChanged: false) { c in c.options.context.calibration = min(2, max(0.5, (c.options.context.calibration ?? 1) * Double(actual) / Double(estimate))) }
                }
                if case .failure(let error) = result, (error as? URLError)?.code != .cancelled { self.generationStatus = error.localizedDescription }
                self.isGenerating = false; self.generationID = nil; self.run = nil; self.persist(immediate: true)
            })
            self.run = run; run.start()
        } catch {
            if retryAnswerID != nil { keepPreviousAnswer(after: error) }
            else { mutate { $0.messages.append(Message(role: .assistant, content: "", state: .failed, error: error.localizedDescription)) } }
            generationStatus = error.localizedDescription; isGenerating = false; generationID = nil; persist(immediate: true)
        }
    }
    func compressNow() {
        guard !isGenerating else { return }
        let token = UUID(); generationID = token; isGenerating = true
        summarize(token: token, continueChat: false)
    }
    private func summarize(token: UUID, continueChat: Bool) {
        guard generationID == token, let c = requestConversation else { return }
        do {
            guard settings.options.externalConsent else { throw AppError.validation("摘要会额外发送历史内容到所选模型并产生费用，请先在高级设置中启用同意开关。") }
            let p: Provider
            if let selected = c.options.context.summaryProviderID, let explicit = providers.first(where: { $0.id == selected }) {
                p = models(for: selected).first(where: { $0.id == (c.options.context.summaryModelID ?? explicit.modelID) })?.apply(to: explicit) ?? explicit
            }
            else if let selected = provider { p = selected }
            else { throw AppError.validation("请选择摘要模型") }
            generationStatus = "正在压缩上下文（原始历史保留）"
            compression = try SummaryService.generate(provider: p, key: KeychainStore.read(p.apiKeyReference) ?? "", conversation: c, senderFactory: senderFactory) { [weak self] result in
                guard let self = self, self.generationID == token else { return }
                self.compression = nil
                switch result {
                case .success(let version):
                    self.mutate(messagesChanged: false) { c in
                        if c.summaries == nil { c.summaries = [] }
                        c.summaries?.append(version); c.activeSummaryID = version.id
                        if !continueChat { c.options.context.strategy = .summary }
                    }
                    self.generationStatus = "摘要已保存"; self.persist(immediate: true)
                case .failure(let error): self.notice = "压缩失败，旧摘要和原始历史已保留。\n" + error.localizedDescription
                }
                if continueChat { self.startRun(token: token) }
                else { self.isGenerating = false; self.generationID = nil }
            }
        } catch {
            notice = error.localizedDescription
            if continueChat { startRun(token: token) }
            else { isGenerating = false; generationID = nil }
        }
    }
    func activateSummary(_ id: UUID?) {
        if let id = id, current?.summaries?.contains(where: { $0.id == id }) != true { return }
        mutate(messagesChanged: false) { $0.activeSummaryID = id }; persist(immediate: true)
    }
    func rollbackSummary() {
        guard let c = current, let versions = c.summaries, let index = versions.firstIndex(where: { $0.id == c.activeSummaryID }) else { return }
        activateSummary(index > 0 ? versions[index - 1].id : nil)
    }
    func savePreset(_ value: PromptPreset) {
        if let i = settings.options.presets.firstIndex(where: { $0.id == value.id }) { settings.options.presets[i] = value }
        else { settings.options.presets.append(value) }
        persist(immediate: true)
    }
    func deletePreset(_ id: UUID) { settings.options.presets.removeAll { $0.id == id }; persist(immediate: true) }
    func importPresets(_ data: Data) throws {
        guard data.count <= 1024 * 1024 else { throw AppError.validation("预设文件不得超过 1 MiB") }
        let values = try JSONDecoder().decode([PromptPreset].self, from: data)
        guard values.count <= 100, values.allSatisfy({ !$0.name.isEmpty && $0.text.count <= 32000 }) else { throw AppError.validation("预设数量或长度超限") }
        for var value in values { value.id = UUID(); settings.options.presets.append(value) }
        persist(immediate: true)
    }
    func stop() {
        guard isGenerating else { return }
        let activeRun = run; let activeCompression = compression
        activeRun?.cancel(); activeCompression?.cancel()
        retryAnswerID = nil
        if isGenerating {
            run = nil; compression = nil; generationID = nil; isGenerating = false; generationStatus = "已停止"
            mutate { c in for i in c.messages.indices where c.messages[i].state == .generating { c.messages[i].state = .stopped } }
            persist(immediate: true)
        } else {
            run = nil; compression = nil; generationID = nil; generationStatus = "已停止"
        }
    }
    /// Name, address and a Keychain credential are sufficient; a model is chosen after discovery.
    func saveProvider(_ input: Provider, newKey: String?, deleteKey: Bool = false) throws {
        var value = input
        value.name = value.name.trimmingCharacters(in: .whitespacesAndNewlines)
        value.baseURL = value.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        value.modelID = value.modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        value.displayName = value.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.displayName.isEmpty { value.displayName = value.modelID }
        _ = try value.endpoint()
        _ = try value.endpoint(models: true)
        guard !value.name.isEmpty else { throw AppError.validation("请填写服务商名称") }
        guard value.customHeaders.allSatisfy({ RequestBuilder.safeHeader($0.key) && !$0.value.contains("\r") && !$0.value.contains("\n") }) else { throw AppError.validation("自定义 Header 只能包含非敏感字段，且不能换行") }
        guard database != nil else { throw AppError.storage("数据库不可用，无法保存配置") }
        if deleteKey { try KeychainStore.delete(value.apiKeyReference) }
        else {
            let key = (newKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveKey = key.isEmpty ? (try KeychainStore.read(value.apiKeyReference) ?? "") : key
            guard !effectiveKey.isEmpty, !effectiveKey.contains("\r"), !effectiveKey.contains("\n") else { throw AppError.validation("请填写有效的 API Key；编辑时留空会保留已存密钥。") }
            if !key.isEmpty { try KeychainStore.write(key, reference: value.apiKeyReference) }
        }
        var next = providers
        if let i = next.firstIndex(where: { $0.id == value.id }) { next[i] = value } else { next.append(value) }
        if deleteKey && value.id == current?.providerID { stop() }
        cancelModelRefresh(value.id)
        providers = next
        if let searchID = settings.options.searchProviderID, !searchProviders.contains(where: { $0.id == searchID }) {
            settings.options.searchProviderID = nil
        }
        resolveProvider(); refreshSearchCredential(); persist(immediate: true)
        if !deleteKey { refreshModels(value.id) }
    }
    func chooseDefaultModel(providerID: UUID, modelID: String) throws {
        guard !isGenerating else { throw AppError.validation("请先停止生成，再选择默认模型。") }
        guard let index = providers.firstIndex(where: { $0.id == providerID }),
              let model = models(for: providerID).first(where: { $0.id == modelID }) else { throw AppError.validation("模型不存在，请刷新模型列表。") }
        // Older conversations may inherit the provider default. Pin their former model before
        // changing that default, so choosing during onboarding cannot switch other histories.
        let previous = providers[index].modelID
        if !previous.isEmpty {
            for i in conversations.indices where conversations[i].providerID == providerID && conversations[i].options.modelID == nil {
                conversations[i].options.modelID = previous
                dirtyConversationIDs.insert(conversations[i].id)
            }
        }
        providers[index].modelID = model.id; providers[index].displayName = model.name
        selectModel(providerID: providerID, modelID: modelID)
        resolveProvider(); persist(immediate: true)
    }
    func deleteProvider(_ id: UUID) throws {
        guard providers.count > 1 else { throw AppError.validation("请至少保留一个服务商") }
        stop()
        cancelModelRefresh(id)
        guard let value = providers.first(where: { $0.id == id }), database != nil else { return }
        let next = providers.filter { $0.id != id }
        try KeychainStore.delete(value.apiKeyReference)
        deletedModelIDs[id] = nil
        providers = next; catalogs.removeAll { $0.id == id }; modelIssues[id] = nil
        if settings.options.searchProviderID == id { settings.options.searchProviderID = nil }
        refreshSearchCredential()
        for i in conversations.indices {
            var changed = false
            if conversations[i].providerID == id {
                conversations[i].providerID = next[0].id; conversations[i].options.modelID = nil
                conversations[i].options.context.calibration = nil
                changed = true
            }
            if conversations[i].options.context.summaryProviderID == id {
                conversations[i].options.context.summaryProviderID = nil
                conversations[i].options.context.summaryModelID = nil
                changed = true
            }
            if changed { dirtyConversationIDs.insert(conversations[i].id) }
        }
        resolveProvider(); persist(immediate: true)
    }
    func importArchive(_ data: Data) throws {
        let incoming = try Self.decodeAndValidateArchive(data)
        try acceptImportedConversations(incoming)
    }
    func importArchive(from url: URL, completion: @escaping (Error?) -> Void = { _ in }) {
        BoundedFileReader.read(url, maxBytes: 80 * 1024 * 1024, limitMessage: "导入文件不得超过 80 MiB") { [weak self] readResult in
            switch readResult {
            case .failure(let error):
                self?.notice = error.localizedDescription; completion(error)
            case .success(let data):
                DispatchQueue.global(qos: .userInitiated).async {
                    let parsed = Result { try Self.decodeAndValidateArchive(data) }
                    DispatchQueue.main.async {
                        guard let self = self else { return }
                        do {
                            try self.acceptImportedConversations(try parsed.get())
                            completion(nil)
                        } catch {
                            self.notice = error.localizedDescription; completion(error)
                        }
                    }
                }
            }
        }
    }
    private static func decodeAndValidateArchive(_ data: Data) throws -> [Conversation] {
        let incoming = try ExportService.decode(data)
        for c in incoming {
            for image in c.messages.flatMap(\.images) + c.draftImages { try ImageService.validateImported(image) }
        }
        return incoming
    }
    private func acceptImportedConversations(_ incoming: [Conversation]) throws {
        let snapshots = incoming.compactMap { $0.character?.snapshot }
        guard hasRoleSnapshotCapacity(snapshots) else { throw CharacterImportError.limit("角色会话快照合计最多64 MiB") }
        guard let p = providers.first else { return }
        var modelIDs: [UUID: Set<String>] = [:]
        var fallbackCount = 0, pendingCount = 0
        for var c in incoming {
            // Import as copies, preserving local records and binding unknown providers locally.
            c.id = UUID()
            if let local = providers.first(where: { $0.id == c.providerID }) {
                // resolveProvider also accepts the configured default outside the catalog.
                if let pin = c.options.modelID, !pin.isEmpty, pin != local.modelID {
                    if modelIDs[local.id] == nil {
                        modelIDs[local.id] = Set(models(for: local.id).map(\.id))
                    }
                    if modelIDs[local.id]?.contains(pin) == false {
                        if !local.modelID.isEmpty, deletedModelIDs[local.id]?.contains(pin) == true {
                            c.options.modelID = nil
                            c.options.context.calibration = nil
                            c.options.hubReasoningEffort = "default"
                            fallbackCount += 1
                        } else {
                            pendingCount += 1
                        }
                    }
                }
            } else {
                c.providerID = p.id
                c.options.modelID = nil
                c.options.context.calibration = nil
            }
            if let summaryID = c.options.context.summaryProviderID, !providers.contains(where: { $0.id == summaryID }) {
                c.options.context.summaryProviderID = nil
                c.options.context.summaryModelID = nil
            }
            for j in c.messages.indices where c.messages[j].state == .generating { c.messages[j].state = .stopped }
            conversations.append(c)
            dirtyConversationIDs.insert(c.id)
        }
        persist(immediate: true)
        let fallback = fallbackCount == 0 ? "" : "其中 \(fallbackCount) 个会话的原模型已在本机删除，已改用对应服务商的默认模型。"
        let pending = pendingCount == 0 ? "" : "\(pendingCount) 个会话已保留原模型绑定。请打开会话，点顶部模型名刷新列表，确认原模型或另选模型。"
        notice = "已导入 \(incoming.count) 个会话。" + fallback + pending + "密钥和服务商不会从聊天文件导入。"
    }
    private func persist(immediate: Bool = false) {
        saveWork?.cancel()
        if immediate { saveNow(urgent: true) }
        else {
            let work = DispatchWorkItem { [weak self] in self?.saveNow(urgent: false) }
            saveWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: work)
        }
    }
    private func saveNow(urgent: Bool = false) {
        guard let database = database else { return }
        commitDraft()
        let keys = dirtyRecords
        guard !keys.isEmpty else { return }
        dirtyRecords.subtract(keys)
        let dirtyConvIDs = keys.contains(.conversations) ? dirtyConversationIDs : []
        let deletedConvIDs = keys.contains(.conversations) ? deletedConversationIDs : []
        if keys.contains(.conversations) { dirtyConversationIDs = []; deletedConversationIDs = [] }
        let selectionSnapshot = selectedID
        let conversationSnapshot: [Conversation]? = keys.contains(.conversations) ? conversations : nil
        let providerSnapshot: [Provider]? = keys.contains(.providers) ? providers : nil
        let settingSnapshot: AppSettings? = keys.contains(.settings) ? settings : nil
        let characterSnapshot: [CharacterRecord]? = keys.contains(.characters) ? characters : nil
        let catalogSnapshot: [ModelCatalog]? = keys.contains(.catalogs) ? catalogs : nil
        disk.async(qos: urgent ? .userInitiated : .utility) { [weak self] in
            var remaining = keys
            do {
                for key in RecordKey.allCases where keys.contains(key) {
                    switch key {
                    case .conversations: try database.saveConversations(conversationSnapshot!, dirtyIDs: dirtyConvIDs, deletedIDs: deletedConvIDs)
                    case .providers: try database.save(providerSnapshot!, key: key.rawValue)
                    case .settings: try database.save(settingSnapshot!, key: key.rawValue)
                    case .catalogs: try database.save(catalogSnapshot!, key: key.rawValue)
                    case .characters: try database.save(characterSnapshot!, key: key.rawValue)
                    case .selection:
                        if let id = selectionSnapshot { try database.save(id, key: key.rawValue) }
                    }
                    remaining.remove(key)
                }
            } catch {
                let retry = remaining
                DispatchQueue.main.async {
                    self?.dirtyRecords.formUnion(retry)
                    if retry.contains(.conversations) {
                        self?.dirtyConversationIDs.formUnion(dirtyConvIDs)
                        self?.deletedConversationIDs.formUnion(deletedConvIDs)
                    }
                    self?.notice = "本地保存失败，请及时导出备份。"
                }
            }
        }
    }
    /// Flush the current buffer and wait behind all already-enqueued serial writes.
    func flushPersistence(completion: @escaping () -> Void = {}) {
        persist(immediate: true)
        disk.async(qos: .userInitiated) { DispatchQueue.main.async(execute: completion) }
    }
}
