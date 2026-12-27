import Foundation

enum ChatWire: String, Codable, CaseIterable {
    case chat, responses, messages

    var title: String {
        switch self {
        case .chat: return "OpenAI Chat Completions（普通聊天）"
        case .responses: return "OpenAI Responses API"
        case .messages: return "Anthropic Messages API"
        }
    }
    var path: String {
        switch self {
        case .chat: return "/v1/chat/completions"
        case .responses: return "/v1/responses"
        case .messages: return "/v1/messages"
        }
    }
}

extension Provider {
    // Keep ambiguous custom routes disabled until the user confirms a protocol.
    var needsProtocolChoice: Bool {
        guard options.wire == nil else { return false }
        let path = options.chatPath
        let base = (URL(string: baseURL)?.path ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let fullPath = "/" + base
        if [fullPath, path].contains(where: { $0.hasSuffix("/responses") || $0.hasSuffix("/messages") }) { return true }
        return usesGatewayDefaults && !["/chat/completions", "/v1/chat/completions"].contains(path)
    }
    var wire: ChatWire { options.wire ?? .chat }

    func migratedProtocol() -> Provider {
        var result = self
        guard kind == .workBuddy else { return self }
        var migrated = options
        migrated.legacyGatewayDefaults = true
        if migrated.wire == nil && !needsProtocolChoice { migrated.wire = .chat }
        result.options = migrated
        result.kind = .openAI
        return result
    }

    mutating func chooseProtocol(_ selection: ChatWire) {
        // An unconfirmed legacy route defaults to .chat even when its path says otherwise.
        let path = options.chatPath
        let route = ChatWire.allCases.first { $0.path == path }
        if (route != nil && route != selection) || (path == "/chat/completions" && selection != .chat) {
            options.chatPath = selection.path
            if options.modelsPath == "/models" { options.modelsPath = "/v1/models" }
        }
        options.wire = selection
    }

    var effectiveProfile: Provider {
        guard wire != .chat else { return self }
        var copy = self
        copy.options.supportsTools = false
        copy.options.supportsPrefix = false
        if wire == .messages { copy.supportsThinking = false }
        return copy
    }

    func endpoint(models: Bool = false, beta: Bool = false) throws -> URL {
        guard !needsProtocolChoice else { throw AppError.validation("旧服务商使用自定义路径，请在 API 服务商中确认协议类型和路径。") }
        let target = models ? options.modelsPath : options.chatPath
        let allowLAN = wire == .chat && options.workBuddy?.allowLANHTTP == true
        var base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = URL(string: base)?.host?.lowercased()
        if (host == "api.anthropic.com" && wire != .messages) ||
           (host == "api.openai.com" && wire == .messages) ||
           (host == "api.deepseek.com" && wire != .chat) {
            throw AppError.validation("协议与官方地址不匹配，请检查服务商设置。")
        }
        guard URL(string: base)?.host != nil else { throw AppError.validation("请填写完整服务商地址。") }
        while base.hasSuffix("/") { base.removeLast() }
        for format in ChatWire.allCases {
            let suffix = String(format.path.dropFirst(3))
            if base.hasSuffix(suffix) {
                guard format == wire else { throw AppError.validation("地址末尾与协议类型不符，请核对完整聊天路径。") }
                if wire != .chat {
                    if !models && target == wire.path { return try Endpoint.url(base, path: suffix, allowLANHTTP: allowLAN) }
                    base.removeLast(suffix.count)
                }
            }
            if options.chatPath.hasSuffix(suffix) && format != wire {
                throw AppError.validation("请在高级兼容设置中核对聊天路径和协议类型。")
            }
        }
        return try Endpoint.url(base, path: target, beta: beta, allowLANHTTP: allowLAN)
    }

    func apiRequest(key: String, models: Bool = false, beta: Bool = false) throws -> URLRequest {
        var request = try JSONHTTPClient.request(url: endpoint(models: models, beta: beta), key: key,
                                                method: models ? "GET" : "POST", timeout: options.timeout, headers: customHeaders)
        if wire == .messages {
            request.setValue(nil, forHTTPHeaderField: "Authorization")
            request.setValue(key.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        }
        return request
    }
}

extension ChatWire {
    func body(provider: Provider, history: [[String: Any]], limit: Int, stream: Bool,
              conversation: Conversation, settings: AppSettings) throws -> [String: Any] {
        var result: [String: Any] = ["model": provider.modelID, "stream": stream]
        var input = [[String: Any]]()
        for message in history {
            guard let role = message["role"] as? String else { throw AppError.malformed }
            if role == "system" {
                result[self == .messages ? "system" : "instructions"] = message["content"]
                continue
            }
            guard role == "user" || role == "assistant" else { throw AppError.validation("此协议暂不支持工具消息。") }
            var entry = message
            if let blocks = message["content"] as? [[String: Any]] {
                var converted = [[String: Any]]()
                for block in blocks {
                    if let text = block["text"] as? String {
                        if !text.isEmpty { converted.append(["type": self == .messages ? "text" : "input_text", "text": text]) }
                    } else if let image = block["image_url"] as? [String: String], let url = image["url"] {
                        if self == .messages {
                            let prefix = "data:image/jpeg;base64,"
                            guard url.hasPrefix(prefix) else { throw AppError.malformed }
                            converted.append(["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": String(url.dropFirst(prefix.count))]])
                        } else { converted.append(["type": "input_image", "image_url": url]) }
                    } else { throw AppError.malformed }
                }
                entry["content"] = converted
            }
            input.append(entry)
        }
        if self == .messages {
            result["messages"] = input
            result["max_tokens"] = limit
        } else {
            result["input"] = input
            result["max_output_tokens"] = limit
            result["store"] = false
            if let effort = ThinkingPolicy.effort(provider, conversation) { result["reasoning"] = ["effort": effort] }
        }
        if provider.options.sendSamplingParameters == true {
            result["temperature"] = min(self == .messages ? 1 : 2, max(0, settings.temperature))
            if self == .responses { result["top_p"] = min(1, max(0.01, settings.topP)) }
        }
        return result
    }
}
