import AppKit
import Foundation

/// Fire-and-forget agent requests: the launcher sends and dismisses, this
/// service runs the call in the background, persists the outcome to the
/// inbox store and posts a notification when it lands.
@MainActor
final class AssistantService {
    let store = AssistantStore()

    /// Called whenever a message row changed (response landed, failed, sent).
    var onUpdated: (() -> Void)?
    /// Streamed text so far for a pending message (in-memory only).
    var onPartial: ((Int64, String) -> Void)?

    private var inFlight: Set<Int64> = []

    /// `imageData` is the explicit attachment (⌘V paste, decided by the
    /// caller). `completion` gets the new row id once it is stored.
    func send(agent: AgentConfig, text: String, imageData: Data?, completion: ((Int64) -> Void)? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        store.insert(agent: agent.name, request: trimmed, imageData: imageData) { [weak self] id in
            guard let self, let id else { return }
            self.dispatch(agent: agent, id: id, text: trimmed, imageData: imageData)
            self.onUpdated?()
            completion?(id)
        }
    }

    func retry(message: AssistantMessage, agent: AgentConfig?) {
        // Prefer the current config for the alias, so a fixed URL/key applies.
        let resolved = agent ?? AgentConfig(name: message.agent, alias: "", type: "openai", baseURL: "")
        store.reset(id: message.id)
        dispatch(agent: resolved, id: message.id, text: message.request, imageData: nil,
                 loadStoredImage: message.hasImage, history: message.history)
        onUpdated?()
    }

    /// Follow-up question in an existing conversation. After an answer, the
    /// finished turn becomes history; after a failure, the new text replaces
    /// the failed question. Returns false while a turn is still pending.
    @discardableResult
    func reply(to message: AssistantMessage, agent: AgentConfig?, text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !inFlight.contains(message.id) else { return false }
        var history = message.history
        switch message.status {
        case .pending:
            return false
        case .failed:
            break
        case .done:
            history.append(AssistantTurn(request: message.request, response: message.response ?? ""))
        }
        let resolved = agent ?? AgentConfig(name: message.agent, alias: "", type: "openai", baseURL: "")
        store.appendTurn(id: message.id, history: history, request: trimmed)
        dispatch(agent: resolved, id: message.id, text: trimmed, imageData: nil,
                 loadStoredImage: message.hasImage, history: history)
        onUpdated?()
        return true
    }

    /// Text streamed so far for a message whose answer is still arriving.
    func liveResponse(for id: Int64) -> String? {
        streamBuffers[id]
    }

    private func dispatch(agent: AgentConfig, id: Int64, text: String, imageData providedImage: Data?,
                          loadStoredImage: Bool = false, history: [AssistantTurn] = []) {
        inFlight.insert(id)
        streamBuffers[id] = nil
        let stream: (String) -> Void = { [weak self] delta in
            self?.streamDelta(id: id, delta: delta)
        }
        Task { [weak self] in
            guard let self else { return }
            let imageData = loadStoredImage ? await self.store.imageData(id: id) : providedImage
            // One inbox row = one conversation for session-aware providers;
            // the row id keeps retries and follow-ups in the same session.
            let sessionID = "heycast-\(id)"
            do {
                let response = try await Self.perform(agent: agent, history: history, question: text,
                                                      imageData: imageData, onDelta: stream, sessionID: sessionID)
                self.store.updateResponse(id: id, response: response)
                NotificationService.shared.post(title: "\(agent.name) responded",
                                                body: String(response.prefix(120)), messageID: id)
            } catch {
                // An image the model can't take comes back as HTTP 400 (in
                // whatever language the provider writes): answer text-only
                // with a clear note instead of failing.
                if imageData != nil, (error as? ProviderHTTPError)?.status == 400 {
                    self.store.reset(id: id)
                    self.streamBuffers[id] = nil
                    do {
                        let response = try await Self.perform(agent: agent, history: history, question: text,
                                                              imageData: nil, onDelta: stream, sessionID: sessionID)
                        let note = "Image not sent — \(agent.name) rejected the request with it; answered text-only."
                        self.store.updateResponse(id: id, response: response, note: note)
                        NotificationService.shared.post(title: "\(agent.name) responded (text only)",
                                                        body: String(response.prefix(120)), messageID: id)
                    } catch {
                        self.fail(id: id, agent: agent, error: error)
                    }
                } else {
                    self.fail(id: id, agent: agent, error: error)
                }
            }
            self.streamBuffers[id] = nil
            self.lastStreamRender[id] = nil
            self.lastStreamPersist[id] = nil
            self.inFlight.remove(id)
            self.onUpdated?()
        }
    }

    private func fail(id: Int64, agent: AgentConfig, error: Error) {
        let failure = Self.describe(error, agentName: agent.name)
        store.updateError(id: id, error: failure.message, detail: failure.detail)
        NotificationService.shared.post(title: "\(agent.name) failed",
                                        body: String(failure.message.prefix(120)), messageID: id)
    }

    /// A short explanation for the inbox, plus the provider's raw text.
    static func describe(_ error: Error, agentName: String) -> (message: String, detail: String?) {
        if let http = error as? ProviderHTTPError {
            let message: String
            switch http.status {
            case 400: message = "\(agentName) rejected the request."
            case 401, 403: message = "\(agentName) rejected the API key. Check it in Settings → Assistant."
            case 404: message = "\(agentName) couldn't find the endpoint or model. Check the base URL and model in Settings."
            case 408, 504: message = "\(agentName) timed out."
            case 413: message = "The request was too large for \(agentName)."
            case 429: message = "\(agentName) is rate limiting requests or the quota is used up. Try again later."
            case 500...599: message = "\(agentName) had a server error. Try again later."
            default: message = "\(agentName) returned an error."
            }
            return (message, "HTTP \(http.status)\n\(http.providerMessage)")
        }
        if let urlError = error as? URLError {
            let message: String
            switch urlError.code {
            case .timedOut: message = "\(agentName) didn't answer in time."
            case .notConnectedToInternet, .networkConnectionLost: message = "You're offline."
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                message = "Couldn't reach \(agentName). Check the base URL."
            default: message = "Couldn't reach \(agentName)."
            }
            return (message, urlError.localizedDescription)
        }
        return ("\(agentName) returned an error.", error.localizedDescription)
    }

    /// Throws ProviderHTTPError for a non-2xx response, with its body.
    private static func checkStatus(_ response: URLResponse, body: URLSession.AsyncBytes) async throws {
        guard let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) else { return }
        var data = Data()
        for try await byte in body {
            data.append(byte)
            if data.count >= 64 * 1024 { break }
        }
        throw ProviderHTTPError(status: http.statusCode, body: data)
    }

    // MARK: - streaming

    private var streamBuffers: [Int64: String] = [:]
    private var lastStreamRender: [Int64: Date] = [:]
    private var lastStreamPersist: [Int64: Date] = [:]

    /// Called for every streamed chunk. Only the in-memory message is
    /// updated (throttled for rendering); the partial text is persisted about
    /// once a second so a crash mid-answer keeps most of it, and the final
    /// text is written when the answer completes.
    private func streamDelta(id: Int64, delta: String) {
        let now = Date()
        streamBuffers[id, default: ""] += delta
        let text = streamBuffers[id] ?? ""
        if lastStreamPersist[id].map({ now.timeIntervalSince($0) >= 1 }) ?? true {
            lastStreamPersist[id] = now
            store.updatePartial(id: id, response: text)
        }
        if let last = lastStreamRender[id], now.timeIntervalSince(last) < 0.12 { return }
        lastStreamRender[id] = now
        onPartial?(id, text)
    }

    // MARK: - agents

    /// Identifies HeyCast to providers that expect a client user agent
    /// (OpenCode Go rejects generic SDK/HTTP-library agents as abuse-prone).
    static let userAgent: String = {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        return "HeyCast/\(version)"
    }()

    /// `history` holds the conversation's earlier turns (empty for a first
    /// question); chat APIs get them as prior messages.
    static func perform(agent: AgentConfig, history: [AssistantTurn] = [], question: String, imageData: Data?,
                        onDelta: @escaping (String) -> Void,
                        sessionID: String) async throws -> String {
        switch agent.type.lowercased() {
        case "anthropic":
            return try await callAnthropic(agent: agent, history: history, question: question,
                                           imageData: imageData, onDelta: onDelta)
        case "mcp":
            return try await callMCP(agent: agent, question: mcpQuestion(history: history, question: question))
        default:
            return try await callOpenAI(agent: agent, history: history, question: question,
                                        imageData: imageData, onDelta: onDelta, sessionID: sessionID)
        }
    }

    /// Earlier turns sent as context — the most recent ones, so a long chat
    /// stays inside the model's context window.
    static let maxHistoryTurns = 20

    /// Chat-API message list: earlier turns, then the new question. The
    /// screenshot belongs to the conversation's first question, so it rides
    /// on that message (and drops out once the chat outgrows the window).
    static func chatMessages(history: [AssistantTurn], question: String, imageData: Data?,
                             userContent: (String, Data?) -> Any) -> [[String: Any]] {
        let kept = history.suffix(maxHistoryTurns)
        var image = kept.count == history.count ? imageData : nil
        var messages: [[String: Any]] = []
        for turn in kept {
            messages.append(["role": "user", "content": userContent(turn.request, image)])
            image = nil
            // Some APIs reject empty assistant content.
            messages.append(["role": "assistant", "content": turn.response.isEmpty ? "(no answer)" : turn.response])
        }
        messages.append(["role": "user", "content": userContent(question, image)])
        return messages
    }

    /// MCP tools take a single text argument, so a follow-up carries the
    /// earlier turns as a transcript in front of the new question.
    static func mcpQuestion(history: [AssistantTurn], question: String) -> String {
        let kept = history.suffix(maxHistoryTurns)
        guard !kept.isEmpty else { return question }
        let transcript = kept.map { "User: \($0.request)\nAssistant: \($0.response)" }.joined(separator: "\n\n")
        return "Conversation so far:\n\n\(transcript)\n\nFollow-up question: \(question)"
    }

    /// OpenAI-compatible chat endpoint (OpenAI, Groq, Ollama, OpenRouter,
    /// z.ai, most self-hosted agents). baseURL includes the version path,
    /// e.g. https://api.openai.com/v1. Streams SSE deltas as they arrive;
    /// falls back to parsing a plain JSON body if the provider ignores
    /// stream:true.
    private static func callOpenAI(agent: AgentConfig, history: [AssistantTurn], question: String,
                                   imageData: Data?, onDelta: @escaping (String) -> Void,
                                   sessionID: String) async throws -> String {
        // Image requests may target a vision-specific model/endpoint (set up
        // for custom agents; wellknown provider presets use one multimodal
        // model, so both stay empty for them).
        var endpoint = agent.baseURL
        var model = agent.model ?? "gpt-4o-mini"
        if imageData != nil {
            if let visionBase = agent.visionBaseURL, !visionBase.isEmpty { endpoint = visionBase }
            if let visionModel = agent.visionModel, !visionModel.isEmpty { model = visionModel }
        }
        var request = URLRequest(url: URL(string: endpoint + "/chat/completions")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key = agent.apiKey, !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        // OpenCode Go requires a stable per-conversation session id for
        // routing/prompt caching (docs/console/go → "Where can I use it?").
        // Each inbox row is one conversation; retries and follow-ups keep
        // the same id. Matches the wellknown preset and hand-pointed agents.
        if agent.provider?.lowercased() == "opencode-go"
            || endpoint.lowercased().contains("opencode.ai/inference") {
            request.setValue(sessionID, forHTTPHeaderField: "x-opencode-session")
        }
        let messages = chatMessages(history: history, question: question, imageData: imageData) { text, image in
            guard let image else { return text }
            // Multimodal: text + image part (base64 data URI).
            return [
                ["type": "text", "text": text],
                ["type": "image_url", "image_url":
                    ["url": "data:image/png;base64,\(image.base64EncodedString())"]],
            ]
        }
        var body: [String: Any] = [
            "model": model,
            "messages": messages,
            "stream": true,
        ]
        // Reasoning effort (low/high/max). Z.AI's Coding Plan maps these 1:1;
        // other OpenAI-compatible providers honor or ignore the field. Only
        // sent when the agent names an explicit effort.
        if let effort = agent.reasoningEffort, !effort.isEmpty {
            body["reasoning_effort"] = effort
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        try await checkStatus(response, body: bytes)
        var full = ""
        var sawStream = false
        var rawBody = ""

        for try await line in bytes.lines {
            rawBody += line + "\n"
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let data = payload.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if let error = json["error"] as? [String: Any], let message = error["message"] as? String {
                throw NSError(domain: "assistant", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: message])
            }
            if let choices = json["choices"] as? [[String: Any]],
               let delta = choices.first?["delta"] as? [String: Any],
               let piece = delta["content"] as? String, !piece.isEmpty {
                sawStream = true
                full += piece
                // The loop runs off the main actor; stream buffers live on it.
                await MainActor.run { onDelta(piece) }
            }
        }
        if sawStream { return full }

        // Fallback: the provider ignored stream:true and answered in one body.
        if let json = try? JSONSerialization.jsonObject(with: Data(rawBody.utf8)) as? [String: Any] {
            if let choices = json["choices"] as? [[String: Any]],
               let message = choices.first?["message"] as? [String: Any],
               let content = message["content"] as? String, !content.isEmpty {
                return content
            }
            if let error = json["error"] as? [String: Any], let message = error["message"] as? String {
                throw NSError(domain: "assistant", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: message])
            }
        }
        throw NSError(domain: "assistant", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "Unexpected response from \(endpoint)"])
    }

    /// Anthropic Messages API. baseURL defaults to https://api.anthropic.com.
    /// Streams content_block_delta text events.
    private static func callAnthropic(agent: AgentConfig, history: [AssistantTurn], question: String,
                                      imageData: Data?, onDelta: @escaping (String) -> Void) async throws -> String {
        var base = agent.baseURL
        if base.isEmpty { base = "https://api.anthropic.com" }
        var request = URLRequest(url: URL(string: base + "/v1/messages")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key = agent.apiKey, !key.isEmpty {
            request.setValue(key, forHTTPHeaderField: "x-api-key")
        }
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let messages = chatMessages(history: history, question: question, imageData: imageData) { text, image in
            guard let image else { return text }
            return [
                ["type": "image", "source": [
                    "type": "base64", "media_type": "image/png",
                    "data": image.base64EncodedString()]],
                ["type": "text", "text": text],
            ]
        }
        let body: [String: Any] = [
            "model": agent.model ?? "claude-sonnet-4-5",
            "max_tokens": 2048,
            "messages": messages,
            "stream": true,
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        try await checkStatus(response, body: bytes)
        var full = ""
        var sawStream = false
        var rawBody = ""

        for try await line in bytes.lines {
            rawBody += line + "\n"
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            guard let data = payload.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if json["type"] as? String == "content_block_delta" {
                if let delta = json["delta"] as? [String: Any],
                   let piece = delta["text"] as? String, !piece.isEmpty {
                    sawStream = true
                    full += piece
                    // The loop runs off the main actor; stream buffers live on it.
                    await MainActor.run { onDelta(piece) }
                }
            } else if let error = json["error"] as? [String: Any], let message = error["message"] as? String {
                throw NSError(domain: "assistant", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: message])
            }
        }
        if sawStream { return full }

        // Fallback: plain JSON body.
        if let json = try? JSONSerialization.jsonObject(with: Data(rawBody.utf8)) as? [String: Any] {
            if let content = json["content"] as? [[String: Any]] {
                let text = content.compactMap { $0["text"] as? String }.joined()
                if !text.isEmpty { return text }
            }
            if let error = json["error"] as? [String: Any], let message = error["message"] as? String {
                throw NSError(domain: "assistant", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: message])
            }
        }
        throw NSError(domain: "assistant", code: 2,
                      userInfo: [NSLocalizedDescriptionKey: "Unexpected response from \(base)"])
    }

    /// MCP streamable-HTTP client: initialize → tools/list → tools/call with
    /// the question as the tool's single required argument. Auth is a Bearer
    /// key for now (OAuth is a planned follow-up).
    private static func callMCP(agent: AgentConfig, question: String) async throws -> String {
        var sessionID: String?
        var nextID = 1

        func rpc(_ method: String, params: [String: Any]? = nil, notification: Bool = false) async throws -> [String: Any] {
            var request = URLRequest(url: URL(string: agent.baseURL)!)
            request.httpMethod = "POST"
            request.timeoutInterval = 120
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
            if let key = agent.apiKey, !key.isEmpty {
                request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            if let sessionID {
                request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id")
            }
            var body: [String: Any] = ["jsonrpc": "2.0", "method": method]
            if !notification {
                body["id"] = nextID
                nextID += 1
            }
            if let params { body["params"] = params }
            request.httpBody = try JSONSerialization.data(withJSONObject: body)

            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw ProviderHTTPError(status: http.statusCode, body: data)
            }
            if let sid = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Mcp-Session-Id") {
                sessionID = sid
            }
            return try Self.parseJSONRPCResponse(data: data, id: notification ? nil : nextID - 1)
        }

        _ = try await rpc("initialize", params: [
            "protocolVersion": "2025-06-18",
            "capabilities": [:],
            "clientInfo": ["name": "HeyCast", "version": "1.0"],
        ])
        _ = try await rpc("notifications/initialized", notification: true)

        let toolsResult = try await rpc("tools/list")
        let tools = (toolsResult["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
        guard !tools.isEmpty else {
            throw NSError(domain: "assistant", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "\(agent.name) exposes no MCP tools"])
        }
        let toolName: String
        var argumentKey = "query"
        if let preferred = agent.tool, tools.contains(where: { $0["name"] as? String == preferred }) {
            toolName = preferred
        } else {
            toolName = tools[0]["name"] as? String ?? "ask"
        }
        if let chosen = tools.first(where: { $0["name"] as? String == toolName }),
           let schema = chosen["inputSchema"] as? [String: Any],
           let required = schema["required"] as? [String], let first = required.first {
            argumentKey = first
        }

        let callResult = try await rpc("tools/call", params: [
            "name": toolName,
            "arguments": [argumentKey: question],
        ])
        if let result = callResult["result"] as? [String: Any] {
            let content = result["content"] as? [[String: Any]] ?? []
            let text = content.compactMap { $0["text"] as? String }.joined(separator: "\n")
            if result["isError"] as? Bool == true {
                throw NSError(domain: "assistant", code: 4,
                              userInfo: [NSLocalizedDescriptionKey: text.isEmpty ? "Tool error" : text])
            }
            if !text.isEmpty { return text }
        }
        if let error = callResult["error"] as? [String: Any], let message = error["message"] as? String {
            throw NSError(domain: "assistant", code: 4,
                          userInfo: [NSLocalizedDescriptionKey: message])
        }
        return "(empty response)"
    }

    /// JSON-RPC replies arrive as a plain JSON body or wrapped in an SSE
    /// stream ("data: {...}" lines); handle both.
    private static func parseJSONRPCResponse(data: Data, id: Int?) throws -> [String: Any] {
        func decode(_ jsonData: Data) throws -> [String: Any] {
            guard let json = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
                throw NSError(domain: "assistant", code: 5,
                              userInfo: [NSLocalizedDescriptionKey: "Malformed agent response"])
            }
            return json
        }
        // Fast path: plain JSON body with a matching (or any) id.
        if let json = try? decode(data) {
            if id == nil { return json }
            if json["id"] as? Int == id || json["result"] != nil || json["error"] != nil {
                return json
            }
        }
        // SSE path: prefer the last data line whose id matches the request,
        // falling back to the last reply-looking line.
        if let text = String(data: data, encoding: .utf8) {
            var lastMatch: [String: Any]?
            var lastReply: [String: Any]?
            for line in text.split(separator: "\n") {
                guard line.hasPrefix("data:") else { continue }
                let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                guard let json = try? decode(Data(payload.utf8)) else { continue }
                if id != nil, json["id"] as? Int == id { lastMatch = json }
                if json["result"] != nil || json["error"] != nil { lastReply = json }
            }
            if let lastMatch { return lastMatch }
            if let lastReply { return lastReply }
        }
        throw NSError(domain: "assistant", code: 5,
                      userInfo: [NSLocalizedDescriptionKey: "No JSON-RPC reply from agent"])
    }
}

/// A provider answered with a non-2xx HTTP status.
struct ProviderHTTPError: LocalizedError {
    let status: Int
    let body: Data

    /// The provider's own error text: `error.message`, `error` or `message`
    /// from a JSON body, else the body as text.
    var providerMessage: String {
        if let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            if let error = json["error"] as? [String: Any], let message = error["message"] as? String { return message }
            if let error = json["error"] as? String { return error }
            if let message = json["message"] as? String { return message }
        }
        let text = String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? HTTPURLResponse.localizedString(forStatusCode: status) : text
    }

    var errorDescription: String? { "HTTP \(status): \(providerMessage)" }
}
