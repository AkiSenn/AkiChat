import Foundation

enum OutputTokenField: String, Codable, CaseIterable { case maxTokens = "max_tokens", maxCompletionTokens = "max_completion_tokens" }

/// WorkBuddy2API-Hub-specific options. Optional on ProviderOptions to keep older persisted data decodable.
struct WorkBuddyOptions: Codable, Equatable {
    var allowLANHTTP = false
    var reasoningEfforts: [String] = []
    var defaultEffort: String?
    var canDisableThinking: Bool?
    var fixedEffort: String?
    var alwaysReasoning: Bool?
}

struct ProviderOptions: Codable, Equatable {
    var wire: ChatWire?
    var chatPath = "/chat/completions"
    var modelsPath = "/models"
    var timeout: Double = 120
    var supportsTools = false
    var supportsSystem = true
    var supportsPrefix = false
    var contextWindow = 32768
    var outputLimit = 4096
    var systemPrompt = ""
    var presetIDs: [UUID] = []
    var tokenLimitField: OutputTokenField?
    var sendSamplingParameters: Bool?
    var modelSystemPrompt: String?
    var modelPresetIDs: [UUID]?
    var legacyGatewayDefaults: Bool?
    var workBuddy: WorkBuddyOptions?
    var reasoning: ReasoningMetadata?
}
extension Provider {
    var options: ProviderOptions {
        get {
            if let advanced = advanced { return advanced }
            var value = ProviderOptions()
            if kind == .deepSeek { value.supportsTools = true; value.supportsPrefix = true; value.contextWindow = 1048576; value.outputLimit = 32768 }
            if kind == .workBuddy { value.supportsTools = true; value.tokenLimitField = .maxTokens; value.sendSamplingParameters = false; value.workBuddy = WorkBuddyOptions() }
            return value
        }
        set { advanced = newValue }
    }
    /// Only new generic configurations adopt /v1; existing saved endpoint paths stay unchanged.
    static var newCompatible: Provider {
        var value = Provider(name: "", baseURL: "https://", modelID: "", displayName: "")
        var options = value.options
        options.chatPath = "/v1/chat/completions"; options.modelsPath = "/v1/models"
        value.options = options
        return value
    }
    static let openAI = Provider(name: "OpenAI", baseURL: "https://api.openai.com/v1", modelID: "", displayName: "手动选择 OpenAI 模型")
    var usesGatewayDefaults: Bool {
        wire == .chat && (kind == .workBuddy || options.legacyGatewayDefaults == true)
    }
}

struct ModelCapabilities: Codable, Equatable {
    var vision: Bool?
    var thinking: Bool?
    var tools: Bool?
    var streaming: Bool?
    var systemPrompt: Bool?
    var prefix: Bool?
}
struct ModelRecord: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var contextWindow: Int?
    var outputLimit: Int?
    var contextWindowOverride: Int?
    var outputLimitOverride: Int?
    var inputModalities: [String] = []
    var outputModalities: [String] = []
    var effort: [String] = []
    var effortOverride: [String]?
    var canDisableThinkingOverride: Bool?
    var metadata: String = "{}"
    var discovered = ModelCapabilities()
    var overrides = ModelCapabilities()
    var favorite = false
    var order = 0
    var manual = false
    var systemPrompt = ""
    var presetIDs: [UUID] = []
    func apply(to base: Provider) -> Provider {
        var result = base
        result.modelID = id; result.displayName = name
        result.supportsVision = overrides.vision ?? discovered.vision ?? (base.wire == .chat ? false : base.supportsVision)
        result.supportsThinking = overrides.thinking ?? discovered.thinking ?? false
        result.supportsStreaming = overrides.streaming ?? discovered.streaming ?? base.supportsStreaming
        var options = result.options
        options.supportsTools = overrides.tools ?? discovered.tools ?? false
        options.supportsSystem = overrides.systemPrompt ?? discovered.systemPrompt ?? base.options.supportsSystem
        options.supportsPrefix = overrides.prefix ?? discovered.prefix ?? false
        options.contextWindow = contextWindowOverride ?? contextWindow ?? base.options.contextWindow
        options.outputLimit = outputLimitOverride ?? outputLimit ?? base.options.outputLimit
        options.modelSystemPrompt = systemPrompt
        options.modelPresetIDs = presetIDs
        let raw = (try? JSONSerialization.jsonObject(with: Data(metadata.utf8))) as? [String: Any] ?? [:]
        let effortInfo = raw["effort"] as? [String: Any] ?? [:]
        let effectiveLevels = effortOverride ?? effort
        let effectiveCanDisable = canDisableThinkingOverride ?? (raw["reasoning_can_disable"] as? Bool)
        let effectiveAlwaysOn = canDisableThinkingOverride == true ? false : (raw["always_reasoning"] as? Bool)
        options.reasoning = ReasoningMetadata(levels: effectiveLevels,
            defaultLevel: raw["reasoning_default_effort"] as? String ?? effortInfo["default_level"] as? String,
            fixedLevel: raw["reasoning_fixed_effort"] as? String,
            canDisable: effectiveCanDisable,
            alwaysOn: effectiveAlwaysOn)
        if result.usesGatewayDefaults {
            var hub = options.workBuddy ?? WorkBuddyOptions()
            hub.reasoningEfforts = effectiveLevels
            hub.defaultEffort = raw["reasoning_default_effort"] as? String ?? effortInfo["default_level"] as? String
            hub.canDisableThinking = effectiveCanDisable
            hub.fixedEffort = raw["reasoning_fixed_effort"] as? String
            hub.alwaysReasoning = effectiveAlwaysOn
            options.workBuddy = hub
        }
        result.options = options
        return result.effectiveProfile
    }
}
struct ModelCatalog: Codable, Identifiable {
    var id: UUID // Provider id
    var models: [ModelRecord] = []
    var syncedAt: Date?
}
enum ContextStrategy: String, Codable, CaseIterable { case automatic, full, window, summary }
enum SearchMode: String, Codable, CaseIterable { case off, automatic, always }
struct ContextOptions: Codable, Equatable {
    var inputBudget = 32768 // total input + reserved output
    var outputBudget = 4096
    var strategy: ContextStrategy = .automatic
    var recentTurns = 8
    var autoCompress = false
    var threshold = 0.75
    var summaryProviderID: UUID?
    var summaryModelID: String?
    var calibration: Double?
}
struct ConversationOptions: Codable, Equatable {
    var modelID: String?
    var hubReasoningEffort: String?
    var context = ContextOptions()
    var systemPrompt = ""
    var presetIDs: [UUID] = []
    var toolsEnabled = false
    var searchMode: SearchMode = .off
    var searchTool = true
    var fetchTool = true
    var dateTool = true
    var calculatorTool = true
    var maxToolRounds = 4
    var prefixEnabled = false
    var assistantPrefix = ""
}
struct SummaryVersion: Codable, Identifiable, Equatable {
    var id = UUID()
    var text: String
    var coveredMessageIDs: [UUID]
    var createdAt = Date()
    var usage: TokenUsage?
    var providerID: UUID
    var modelID: String
}
struct PromptPreset: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var text: String
    var enabled = true
    static let defaults: [PromptPreset] = [
        PromptPreset(name: "通用助手", text: "提供准确、清楚、有帮助的回答。"),
        PromptPreset(name: "中文技术助手", text: "用清晰中文解释技术问题，标注不确定性。"),
        PromptPreset(name: "Swift 专家", text: "你擅长 Swift 和原生 iOS 开发；回答时关注 API 可用性和可维护性。"),
        PromptPreset(name: "翻译助手", text: "忠实保留原意、术语与语气，并给出自然的译文。"),
        PromptPreset(name: "编程助手", text: "优先给出可验证的实现，解释关键假设和测试方法。")]
}
struct GlobalOptions: Codable, Equatable {
    var presets: [PromptPreset] = PromptPreset.defaults
    var presetIDs: [UUID] = []
    var promptEnabled = true
    var externalConsent = false
    var searchConsent: Bool? // nil reads the legacy shared consent without modifying it
    var searchProviderID: UUID?
    var searchCount = 5
    var roleplayUserName: String?
    var imageDimension = 2048
    var imageQuality = 0.82
}
extension Conversation {
    var options: ConversationOptions {
        get { advanced ?? ConversationOptions() }
        set { advanced = newValue }
    }
    // Copy value types, sharing immutable attachment data. Message IDs are also
    // SwiftUI row identities, so a fork must not inherit expansion or scroll state.
    func fork(through target: UUID) -> Conversation? {
        guard let end = messages.firstIndex(where: { $0.id == target }),
              messages[end].role == .user || messages[end].role == .assistant else { return nil }
        var copy = self
        copy.id = UUID()
        copy.title = "分叉 · " + String(title.prefix(95))
        copy.updatedAt = Date()
        copy.draft = ""
        copy.draftImages = []
        var ids = [UUID: UUID]()
        copy.messages = Array(messages[...end])
        for i in copy.messages.indices {
            guard copy.messages[i].state != .generating else { return nil }
            let newID = UUID()
            ids[copy.messages[i].id] = newID
            copy.messages[i].id = newID
        }
        if let greeting = character?.greetingMessageID {
            copy.character?.greetingMessageID = ids[greeting]
        }
        // Never pass future turns back through a summary, even via rollback.
        copy.summaries = summaries?.compactMap { version -> SummaryVersion? in
            let covered = version.coveredMessageIDs.compactMap { ids[$0] }
            guard !covered.isEmpty, covered.count == version.coveredMessageIDs.count else { return nil }
            var retained = version
            retained.coveredMessageIDs = covered
            return retained
        }
        if copy.activeSummary == nil { copy.activeSummaryID = nil }
        return copy
    }

    // An edit can keep the original message ID while changing its content.
    // Invalidate every overlapping version before it can be restored or forked.
    mutating func invalidateSummaries(affecting ids: Set<UUID>) {
        guard !ids.isEmpty, summaries?.isEmpty == false else { return }
        summaries?.removeAll { version in
            version.coveredMessageIDs.contains { ids.contains($0) }
        }
        if activeSummary == nil { activeSummaryID = nil }
    }

    var activeSummary: SummaryVersion? { summaries?.first { $0.id == activeSummaryID } }
}
extension AppSettings {
    var options: GlobalOptions {
        get { advanced ?? GlobalOptions() }
        set { advanced = newValue }
    }
}

struct ToolCall: Codable, Identifiable, Equatable {
    struct Function: Codable, Equatable { var name: String; var arguments: String }
    var id: String
    var type = "function"
    var function: Function
}
struct SearchSource: Codable, Identifiable, Equatable {
    var id: String { url }
    var title: String
    var url: String
    var summary: String
    var query: String
}
struct ToolRecord: Codable, Identifiable, Equatable {
    var id: String { call.id }
    var call: ToolCall
    var result: String
    var failed = false
    var createdAt = Date()
    var sources: [SearchSource] = []
}
