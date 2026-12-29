import Foundation

/// The transport owns one decoder per request on its serial delegate queue.
struct WireDecoder {
    typealias Object = [String: Any]
    let wire: ChatWire
    private(set) var ended = false
    private var started = false
    private var stopped = false
    private var activeBlock: Int?
    private var input = 0
    private var output = 0

    init(_ wire: ChatWire) { self.wire = wire }

    // Both protocols append deltas until the terminal event. Track lengths instead
    // of retaining a second snapshot (which would copy long strings on append).
    @discardableResult
    mutating func consume(_ data: Data, streaming: Bool, snapshot: inout ChatSnapshot) throws -> Bool {
        let textBytes = snapshot.content.utf8.count
        let reasoningBytes = snapshot.reasoning.utf8.count
        let previousUsage = snapshot.usage
        let previousFinish = snapshot.finishReason
        guard let event = try? JSONSerialization.jsonObject(with: data) as? Object else { throw AppError.malformed }
        let type = event["type"] as? String ?? ""
        guard type != "error", type != "response.failed", !(event["error"] is Object) else {
            throw AppError.validation("服务商返回错误，已停止生成。请检查模型权限和额度后重试。")
        }
        if wire == .messages {
            try anthropic(event, type, streaming, &snapshot)
        } else {
            try responses(event, type, streaming, &snapshot)
        }
        guard snapshot.content.utf8.count + snapshot.reasoning.utf8.count <= 8 * 1024 * 1024 else {
            throw AppError.validation("回答超过客户端长度限制。")
        }
        return ended || snapshot.content.utf8.count != textBytes || snapshot.reasoning.utf8.count != reasoningBytes ||
            snapshot.usage != previousUsage || snapshot.finishReason != previousFinish
    }

    private mutating func usage(_ object: Object, _ snapshot: inout ChatSnapshot) {
        guard let usage = object["usage"] as? Object else { return }
        func count(_ name: String) -> Int { min(1_000_000_000, max(0, usage[name] as? Int ?? 0)) }
        if usage["input_tokens"] != nil {
            input = count("input_tokens") + count("cache_read_input_tokens") + count("cache_creation_input_tokens")
        }
        if usage["output_tokens"] != nil { output = count("output_tokens") }
        snapshot.usage = TokenUsage(prompt_tokens: input, completion_tokens: output,
                                    total_tokens: usage["total_tokens"] as? Int ?? (input + output))
    }

    private func append(_ block: Object, _ snapshot: inout ChatSnapshot) throws {
        switch block["type"] as? String {
        case "text", "output_text", "text_delta": snapshot.content += block["text"] as? String ?? ""
        case "thinking", "thinking_delta": snapshot.reasoning += block["thinking"] as? String ?? ""
        case "refusal": snapshot.content += block["refusal"] as? String ?? ""
        case "tool_use", "server_tool_use", "input_json_delta": throw AppError.validation("此协议暂不支持工具调用。")
        default: break
        }
    }

    private mutating func anthropic(_ event: Object, _ type: String, _ stream: Bool, _ snapshot: inout ChatSnapshot) throws {
        if !stream {
            guard type == "message", let blocks = event["content"] as? [Object] else { throw AppError.malformed }
            for block in blocks { try append(block, &snapshot) }
            usage(event, &snapshot)
            try finishMessage(event, &snapshot)
            ended = true
            return
        }
        switch type {
        case "message_start":
            guard !started, let message = event["message"] as? Object else { throw AppError.malformed }
            started = true
            usage(message, &snapshot)
        case "content_block_start":
            guard started, !stopped, activeBlock == nil, let index = event["index"] as? Int,
                  let block = event["content_block"] as? Object else { throw AppError.malformed }
            activeBlock = index
            try append(block, &snapshot)
        case "content_block_delta", "content_block_stop":
            guard let index = activeBlock, index == event["index"] as? Int else { throw AppError.malformed }
            if type == "content_block_stop" { activeBlock = nil; return }
            guard let delta = event["delta"] as? Object else { throw AppError.malformed }
            try append(delta, &snapshot)
        case "message_delta":
            guard started, activeBlock == nil, let delta = event["delta"] as? Object else { throw AppError.malformed }
            usage(event, &snapshot)
            if delta["stop_reason"] is String { try finishMessage(delta, &snapshot); stopped = true }
        case "message_stop":
            guard stopped, activeBlock == nil else { throw AppError.interrupted }
            ended = true
        default: break // ping and future event types
        }
    }

    private func finishMessage(_ object: Object, _ snapshot: inout ChatSnapshot) throws {
        guard let reason = object["stop_reason"] as? String else { throw AppError.interrupted }
        switch reason {
        case "max_tokens", "model_context_window_exceeded": snapshot.finishReason = "length"
        case "end_turn", "stop_sequence", "refusal": snapshot.finishReason = reason
        default: throw AppError.validation("服务商要求继续处理，当前不支持此结束方式。")
        }
    }

    private mutating func responses(_ event: Object, _ type: String, _ stream: Bool, _ snapshot: inout ChatSnapshot) throws {
        var response = event
        if stream {
            switch type {
            case "response.output_text.delta", "response.refusal.delta", "response.reasoning_summary_text.delta":
                guard let delta = event["delta"] as? String else { throw AppError.malformed }
                if type == "response.reasoning_summary_text.delta" { snapshot.reasoning += delta }
                else { snapshot.content += delta }
                return
            case "response.completed", "response.incomplete":
                guard let value = event["response"] as? Object else { throw AppError.malformed }
                response = value
            default: return
            }
        }
        usage(response, &snapshot)
        var final = ChatSnapshot()
        for item in response["output"] as? [Object] ?? [] {
            switch item["type"] as? String {
            case "message":
                for part in item["content"] as? [Object] ?? [] { try append(part, &final) }
            case "reasoning":
                for part in item["summary"] as? [Object] ?? [] { final.reasoning += part["text"] as? String ?? "" }
            default: throw AppError.validation("此协议暂不支持该输出或工具调用。")
            }
        }
        let status = response["status"] as? String
        if status == "completed" && (!stream || type == "response.completed") {
            // Only a confirmed completion may replace the provisional deltas.
            if !final.content.isEmpty { snapshot.content = final.content }
            if !final.reasoning.isEmpty { snapshot.reasoning = final.reasoning }
            snapshot.finishReason = "stop"
        } else if status == "incomplete" && (!stream || type == "response.incomplete") {
            // A partial output can be an older prefix of what was already displayed.
            // Accept extensions, but never truncate or duplicate the received text.
            // A delta can end inside a grapheme (e.g. before an emoji modifier).
            // Keep canonical character matches as well as literal byte prefixes.
            func extendsDelta(_ text: String, _ delta: String) -> Bool {
                text.utf8.starts(with: delta.utf8) || text.hasPrefix(delta)
            }
            if extendsDelta(final.content, snapshot.content) { snapshot.content = final.content }
            if extendsDelta(final.reasoning, snapshot.reasoning) { snapshot.reasoning = final.reasoning }
            guard (response["incomplete_details"] as? Object)?["reason"] as? String == "max_output_tokens" else {
                throw AppError.interrupted
            }
            snapshot.finishReason = "length"
        } else { throw AppError.interrupted }
        ended = true
    }
}
