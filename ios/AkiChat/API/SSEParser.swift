import Foundation

/// Parses bytes, not independently decoded network chunks: split UTF-8 stays intact.
struct SSEParser {
    private var line = Data()
    private var eventLines: [String] = []
    private var pendingCR = false
    private var started = false
    private var eventBytes = 0
    mutating func feed(_ data: Data) throws -> [String] {
        var events: [String] = []
        try feed(data) { events.append($0) }
        return events
    }
    // Deliver each complete event before a malformed later line can abort this chunk.
    mutating func feed(_ data: Data, onEvent: (String) throws -> Void) throws {
        for byte in data {
            if pendingCR {
                pendingCR = false
                if byte == 10 { continue }
            }
            if byte == 13 || byte == 10 {
                try finishLine(onEvent: onEvent)
                pendingCR = byte == 13
            } else {
                line.append(byte)
                guard line.count <= 2 * 1024 * 1024 else { throw AppError.malformed }
            }
        }
    }
    mutating func finish() throws -> [String] {
        // Accept a trailing [DONE] marker at EOF even when a proxy omits the final blank line,
        // while still rejecting any incomplete JSON/data event.
        if !line.isEmpty {
            guard var text = String(data: line, encoding: .utf8) else { throw AppError.malformed }
            if !started { started = true; if text.hasPrefix("\u{feff}") { text.removeFirst() } }
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            if trimmed == "data: [DONE]" || trimmed == "data:[DONE]" {
                line.removeAll(keepingCapacity: true)
                if eventLines.isEmpty { return ["[DONE]"] }
            } else {
                throw AppError.interrupted
            }
        }
        if !eventLines.isEmpty {
            let joined = eventLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if joined == "[DONE]" {
                eventLines.removeAll(keepingCapacity: true); eventBytes = 0
                return ["[DONE]"]
            }
            throw AppError.interrupted
        }
        return []
    }
    private mutating func finishLine(onEvent: (String) throws -> Void) throws {
        guard var text = String(data: line, encoding: .utf8) else { throw AppError.malformed }
        line.removeAll(keepingCapacity: true)
        if !started { started = true; if text.hasPrefix("\u{feff}") { text.removeFirst() } }
        if text.isEmpty {
            if !eventLines.isEmpty {
                let payload = eventLines.joined(separator: "\n")
                if !payload.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    try onEvent(payload)
                }
                eventLines.removeAll(keepingCapacity: true)
            }
            eventBytes = 0
        } else if text.hasPrefix("data:") || text == "data" {
            var value = text == "data" ? "" : String(text.dropFirst(5))
            if value.hasPrefix(" ") { value.removeFirst() }
            eventBytes += value.utf8.count
            guard eventBytes <= 2 * 1024 * 1024 else { throw AppError.malformed }
            eventLines.append(value)
        }
    }
}

struct ChatEnvelope: Decodable {
    struct ToolDelta: Decodable {
        struct Function: Decodable { var name: String?; var arguments: String? }
        var index: Int?
        var id: String?
        var type: String?
        var function: Function?
    }
    struct Choice: Decodable {
        struct Part: Decodable {
            var content: String?
            var reasoning_content: String?
            var reasoning: String?
            var tool_calls: [ToolDelta]?
            var reasoningText: String? { reasoning_content ?? reasoning }
        }
        var delta: Part?
        var message: Part?
        var finish_reason: String?
    }
    struct Failure: Decodable {
        var message: String?
        var type: String?
        var code: String?
        private enum CodingKeys: String, CodingKey { case message, type, code }
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            message = try container.decodeIfPresent(String.self, forKey: .message)
            type = try container.decodeIfPresent(String.self, forKey: .type)
            if let text = try? container.decodeIfPresent(String.self, forKey: .code) {
                code = text
            } else if let number = try? container.decodeIfPresent(Int.self, forKey: .code) {
                code = String(number)
            } else {
                code = nil
            }
        }
    }
    var choices: [Choice]?
    var usage: TokenUsage?
    var error: Failure?
    static func decode(_ data: Data) throws -> ChatEnvelope {
        let envelope: ChatEnvelope
        do { envelope = try JSONDecoder().decode(ChatEnvelope.self, from: data) }
        catch { throw AppError.malformed }
        if let failure = envelope.error {
            let safe = sanitizeError(failure.message ?? failure.code ?? failure.type)
            throw safe.isEmpty ? AppError.malformed : AppError.validation("服务返回错误：\(safe)")
        }
        guard envelope.choices != nil || envelope.usage != nil else { throw AppError.malformed }
        return envelope
    }
    private static func sanitizeError(_ raw: String?) -> String {
        guard let raw = raw else { return "" }
        let single = raw.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !single.isEmpty else { return "" }
        let lower = single.lowercased()
        if lower.contains("bearer ") || lower.contains("sk-") || lower.contains("api_key") || lower.contains("apikey") || lower.contains("authorization") {
            return "服务商报告了错误（已隐藏可能包含凭据的详情），请检查密钥与参数配置。"
        }
        return String(single.prefix(200))
    }
}
