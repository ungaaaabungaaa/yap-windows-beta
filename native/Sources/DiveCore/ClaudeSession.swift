import Foundation

/// Swap this to use another brain.
public protocol Brain: AnyObject {
    func lines(for turn: String, picture: Glimpse?) -> AsyncThrowingStream<String, Error>
    func warm()
    func stop()
    /// Drops a picture that is still part of the conversation.
    func forget()
}
public extension Brain {
    func forget() {}
    func lines(for turn: String) -> AsyncThrowingStream<String, Error> { lines(for: turn, picture: nil) }
}

public struct BrainError: LocalizedError {
    public let errorDescription: String?
    public init(_ s: String) { errorDescription = s }
}

/// A warm `claude` process on the owner's own Claude Code login. It gets no
/// tools, no MCP servers and no settings: it can only return text.
public final class ClaudeSession: Brain, @unchecked Sendable {
    public typealias Reply = AsyncThrowingStream<String, Error>.Continuation
    private let model: String
    private let quick: Bool
    private let folder: URL
    private let system: String
    private let queue = DispatchQueue(label: "dive.claude")
    private var process: Process?
    private var input: FileHandle?
    private var buffer = Data()
    private var text = ""
    private var turns = 0
    private var turnID = 0
    private var answers = 0
    private var lastWord = ContinuousClock.now
    private var reply: Reply?
    private var busy = false
    private var pictured = false, stale = false
    private var waiting: [(String, Glimpse?, Reply)] = []

    public init(model: String, quick: Bool, folder: URL, apps: [String] = []) {
        self.model = model; self.quick = quick; self.folder = folder; system = Prompt.instructions(apps: apps)
    }

    public static func executable() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let nvm = "\(home)/.nvm/versions/node"
        let node = ((try? FileManager.default.contentsOfDirectory(atPath: nvm)) ?? []).sorted().reversed().map { "\(nvm)/\($0)/bin" }
        return (["\(home)/.local/bin", "\(home)/.claude/local", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.npm-global/bin", "\(home)/.bun/bin", "\(home)/.volta/bin"] + node)
            .map { $0 + "/claude" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// The owner's plan login only. API keys and other Claude settings stay out, so no request is billed to a key.
    /// A login kept in another folder, or a long-lived plan token, still works. An npm install finds its node.
    static func environment(_ path: String) -> [String: String] {
        let keep: Set<String> = ["CLAUDE_CONFIG_DIR", "CLAUDE_CODE_OAUTH_TOKEN"]
        var env = ProcessInfo.processInfo.environment.filter { keep.contains($0.key) || (!$0.key.hasPrefix("CLAUDE") && !$0.key.hasPrefix("ANTHROPIC")) }
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().deletingLastPathComponent().path
        env["PATH"] = "\((path as NSString).deletingLastPathComponent):\(real):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        return env
    }

    /// The first turn of a session is slow, so spend it before it is needed.
    public func warm() {
        let stream = lines(for: "App: none\nTargets:\n(none)\nRequest: reply done")
        Task { do { for try await _ in stream {} } catch {} }
    }

    public func lines(for turn: String, picture: Glimpse?) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { out in
            queue.async { self.waiting.append((turn, picture, out)); self.next() }
        }
    }

    public func stop() { queue.async { self.teardown(nil) } }

    /// A conversation keeps its pictures. Once the request that needed them ends, start a clean one.
    public func forget() {
        queue.async {
            guard self.pictured else { return }
            self.stale = true
            if !self.busy { self.renew() }
        }
    }

    private func renew() {
        let old = process
        process = nil; input = nil
        old?.terminate()
        if waiting.isEmpty { warm() }
    }

    private func next() {
        guard !busy, !waiting.isEmpty else { return }
        let (turn, picture, out) = waiting.removeFirst()
        do { try start() } catch { out.finish(throwing: error); return next() }
        busy = true; text = ""; turns += 1; reply = out
        turnID += 1; answers = 0; lastWord = .now
        if picture != nil { pictured = true }
        watch(turnID, slow: picture != nil)
        let content: Any = picture.map { [["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": $0.base64]], ["type": "text", "text": turn]] as [[String: Any]] } ?? turn
        let message: [String: Any] = ["type": "user", "message": ["role": "user", "content": content]]
        do {
            var data = try JSONSerialization.data(withJSONObject: message)
            data.append(10)
            try input?.write(contentsOf: data)
        } catch { teardown(BrainError("Claude stopped. Try again.")) }
    }

    /// A stalled reply ends the request. Late steps must never run on a changed screen.
    private func watch(_ id: Int, slow: Bool) {
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.busy, self.turnID == id else { return }
            // The first turn of a fresh process is slower.
            let limit: Duration = self.quick ? (self.turns <= 1 || slow ? .seconds(20) : .seconds(12)) : .seconds(60)
            if self.lastWord.duration(to: .now) < limit { return self.watch(id, slow: slow) }
            self.teardown(BrainError("Claude took too long, so I stopped. Try again."))
            if !self.busy, self.waiting.isEmpty { self.warm() }
        }
    }

    private func start() throws {
        if process?.isRunning == true { return }
        guard let path = Self.executable() else { throw BrainError("Claude Code is not installed. Install it and sign in, or choose another AI model in the OsmoDive window.") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let p = Process(), stdin = Pipe(), stdout = Pipe()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = ["-p", "--model", model, "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                       "--include-partial-messages", "--tools", "", "--strict-mcp-config", "--setting-sources", "",
                       "--disable-slash-commands", "--no-session-persistence", "--system-prompt", system]
            + (quick ? [] : ["--effort", "low"])
        var env = Self.environment(path)
        if quick { env["MAX_THINKING_TOKENS"] = "0" }
        p.environment = env
        p.currentDirectoryURL = folder
        p.standardInput = stdin; p.standardOutput = stdout; p.standardError = FileHandle.nullDevice
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        stdout.fileHandleForReading.readabilityHandler = { [weak self, weak p] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            self?.queue.async {
                guard let self, let p, p === self.process else { return }
                if data.isEmpty {
                    self.teardown(BrainError("Claude stopped. Open Claude Code and check you are signed in."))
                } else { self.read(data) }
            }
        }
        buffer = Data(); turns = 0; pictured = false; stale = false
        try p.run()
        process = p; input = stdin.fileHandleForWriting
    }

    private func teardown(_ error: Error?) {
        let old = process
        process = nil; input = nil; busy = false
        if old?.isRunning == true { old?.terminate() }
        reply?.finish(throwing: error ?? CancellationError()); reply = nil
        if error == nil {
            waiting.forEach { $0.2.finish(throwing: CancellationError()) }
            waiting = []
        } else { next() }
    }

    private func read(_ data: Data) {
        buffer.append(data)
        while let end = buffer.firstIndex(of: 10) {
            let line = Data(buffer[buffer.startIndex..<end])
            buffer = Data(buffer[buffer.index(after: end)...])
            guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            switch event["type"] as? String {
            case "stream_event":
                // A second answer in one turn is a retry. Its steps may already have run.
                if (event["event"] as? [String: Any])?["type"] as? String == "message_start" {
                    answers += 1
                    if answers > 1 { return teardown(BrainError("Claude's reply broke off, so I stopped. Try again.")) }
                }
                guard let delta = (event["event"] as? [String: Any])?["delta"] as? [String: Any],
                      delta["type"] as? String == "text_delta", let more = delta["text"] as? String else { continue }
                text += more; lastWord = .now
                while let cut = text.firstIndex(of: "\n") {
                    reply?.yield(String(text[..<cut]))
                    text = String(text[text.index(after: cut)...])
                }
            case "result":
                if event["is_error"] as? Bool == true {
                    reply?.finish(throwing: BrainError("Claude: \((event["result"] as? String ?? "request failed").prefix(160))"))
                } else {
                    if !text.isEmpty { reply?.yield(text) }
                    reply?.finish()
                }
                reply = nil; busy = false
                // Old target lists only add delay and cost. Start clean.
                if turns >= 16 || stale { renew() }
                next()
            default: continue
            }
        }
    }
}
