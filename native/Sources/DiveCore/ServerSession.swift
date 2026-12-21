import Foundation

/// Any server with the OpenAI chat format: OpenAI, OpenRouter, Gemini, Ollama, LM Studio and others.
/// Each request stands alone, so one object can answer several at once.
public final class ServerSession: Brain, @unchecked Sendable {
    private let url: URL, model: String, key: String?, local: Bool, system: String
    private let net: URLSession
    private let lock = NSLock()
    private var work: [UUID: Task<Void, Never>] = [:]

    public init(_ server: URL, model: String, key: String?, local: Bool, apps: [String] = [], configuration: URLSessionConfiguration = .ephemeral) {
        url = server.appendingPathComponent("chat/completions")
        self.model = model.trimmingCharacters(in: .whitespacesAndNewlines); self.key = key; self.local = local
        system = Prompt.instructions(apps: apps)
        configuration.urlCache = nil; configuration.httpShouldSetCookies = false
        // Without a byte, then in total. A local model may first have to load, and some servers send empty lines while they wait.
        configuration.timeoutIntervalForRequest = local ? 90 : 45
        configuration.timeoutIntervalForResource = local ? 180 : 90
        net = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }
    deinit { net.invalidateAndCancel() }

    /// Loads a local model into memory. Never spends money on a paid server.
    public func warm() {
        guard local else { return }
        let stream = lines(for: "App: none\nTargets:\n(none)\nRequest: reply done")
        Task { do { for try await _ in stream {} } catch {} }
    }

    public func stop() { lock.lock(); let all = work.values; work = [:]; lock.unlock(); all.forEach { $0.cancel() } }

    public func lines(for turn: String, picture: Glimpse?) -> AsyncThrowingStream<String, Error> {
        let (stream, out) = AsyncThrowingStream<String, Error>.makeStream()
        let id = UUID()
        lock.lock()
        work[id] = Task { [weak self] in
            do { try await self?.ask(turn, picture) { out.yield($0) }; out.finish() } catch { out.finish(throwing: Self.plain(error)) }
            self?.forget(id)
        }
        let task = work[id]
        lock.unlock()
        out.onTermination = { if case .cancelled = $0 { task?.cancel() } }
        return stream
    }

    private func forget(_ id: UUID) { lock.lock(); work[id] = nil; lock.unlock() }

    private func ask(_ turn: String, _ picture: Glimpse?, _ say: (String) -> Void) async throws {
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key, !key.isEmpty { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        let content: Any = picture.map { [["type": "text", "text": turn], ["type": "image_url", "image_url": ["url": $0.link]]] as [[String: Any]] } ?? turn
        var payload: [String: Any] = [
            "model": model,
            "stream": true,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": content],
            ],
        ]
        // Keep GPT reasoning models snappy (1s instead of 10s+ thinking) when used as a live action planner.
        if !local, model.lowercased().hasPrefix("gpt-") {
            payload["reasoning_effort"] = "low"
        }
        r.httpBody = try JSONSerialization.data(withJSONObject: payload)

        // Bounded retry for transient 502/503/504 responses while a proxy/model warms up.
        let maxAttempts = 3
        var lastBytes: URLSession.AsyncBytes?
        var lastCode = 0
        for attempt in 1...maxAttempts {
            let (bytes, answer) = try await net.bytes(for: r)
            let http = answer as? HTTPURLResponse
            let code = http?.statusCode ?? 0
            if code == 200 {
                lastBytes = bytes
                lastCode = 200
                break
            }
            lastCode = code
            if (code == 502 || code == 503 || code == 504) && attempt < maxAttempts {
                let retryAfter = http?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
                let delaySeconds = min(4.0, max(0.5, retryAfter ?? (0.8 * Double(attempt))))
                try await Task.sleep(for: .milliseconds(Int(delaySeconds * 1000)))
                continue
            }
            break
        }

        // The server's own words are not shown: they can repeat part of a key.
        switch lastCode {
        case 200: break
        case 401, 403: throw BrainError("The AI server did not accept the key.")
        case 402: throw BrainError("The AI account has no credit left.")
        case 404: throw BrainError("The AI server does not have the model \(model).")
        case 429: throw BrainError("The AI account reached its limit. Wait a little.")
        case 502, 503, 504: throw BrainError("The AI model \(model) is temporarily unavailable (HTTP \(lastCode)). Try another model in Pilot settings.")
        case let code: throw BrainError("The AI server answered with error \(code).")
        }
        guard let bytes = lastBytes else { throw BrainError("The AI server returned no response.") }

        var reply = Reply(), ended = false, gotContent = false, rawLines: [String] = []
        for try await line in bytes.lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if trimmed.hasPrefix("data:") {
                let data = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if data == "[DONE]" { ended = true; break }
                guard let row = try? JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any] else { continue }
                if row["error"] != nil { throw BrainError("The AI server stopped with an error.") }
                guard let first = (row["choices"] as? [[String: Any]])?.first else { continue }
                if let more = (first["delta"] as? [String: Any])?["content"] as? String, !more.isEmpty {
                    gotContent = true
                    reply.add(more).forEach(say)
                } else if let full = (first["message"] as? [String: Any])?["content"] as? String, !full.isEmpty {
                    gotContent = true
                    ended = true
                    reply.add(full).forEach(say)
                }
                if let why = first["finish_reason"] as? String, !why.isEmpty {
                    guard why == "stop" || why == "end_turn" else { throw BrainError("The AI model's answer was cut off.") }
                    ended = true
                }
            } else {
                rawLines.append(trimmed)
            }
        }
        // Fallback: some proxies return a single non-SSE JSON object even when stream=true.
        if !gotContent && !rawLines.isEmpty {
            let joined = rawLines.joined(separator: "\n")
            if let row = try? JSONSerialization.jsonObject(with: Data(joined.utf8)) as? [String: Any] {
                if row["error"] != nil { throw BrainError("The AI server stopped with an error.") }
                if let first = (row["choices"] as? [[String: Any]])?.first,
                   let full = (first["message"] as? [String: Any])?["content"] as? String, !full.isEmpty {
                    gotContent = true
                    ended = true
                    reply.add(full).forEach(say)
                }
            }
        }
        // Half a line must never run as a step.
        guard ended else { throw BrainError("The AI model's answer broke off.") }
        reply.end().forEach(say)
    }

    private static func plain(_ error: Error) -> Error {
        guard let e = error as? URLError else { return error }
        switch e.code {
        case .cancelled: return CancellationError()
        case .timedOut: return BrainError("The AI model took too long, so I stopped. Try again.")
        case .cannotConnectToHost, .cannotFindHost: return BrainError("The AI server is not running or cannot be reached.")
        default: return BrainError("The connection to the AI server failed.")
        }
    }

    /// The models a server offers, for the picker.
    public static func models(_ server: URL, key: String?, timeout: TimeInterval = 8, configuration: URLSessionConfiguration = .ephemeral) async throws -> [String] {
        configuration.timeoutIntervalForRequest = timeout
        let net = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        defer { net.finishTasksAndInvalidate() }
        var r = URLRequest(url: server.appendingPathComponent("models"))
        if let key, !key.isEmpty { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        do {
            let (data, answer) = try await net.data(for: r)
            guard (answer as? HTTPURLResponse)?.statusCode == 200 else { throw BrainError("The server did not list its models.") }
            let rows = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["data"] as? [[String: Any]] ?? []
            return rows.compactMap { $0["id"] as? String }.sorted()
        } catch { throw plain(error) }
    }
}

/// A redirect could carry the key and the names on screen to another server.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse, newRequest _: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
