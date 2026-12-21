import Foundation

/// Which AI plans the requests that simple commands cannot handle.
public struct ModelChoice: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable { case claude, chatgpt, local, api }
    public var kind: Kind
    public var address: String
    public var model: String
    /// Takes over for hard requests. Empty means the same model.
    public var strong: String

    public init(_ kind: Kind, address: String = "", model: String = "", strong: String = "") {
        self.kind = kind; self.address = address; self.model = model; self.strong = strong
    }

    /// Plans started while the owner is still talking. Each one costs usage, or slows a local model down.
    public var earlyPlans: Int { switch kind { case .claude, .chatgpt: 3; case .api: 1; case .local: 0 } }

    public static let presets: [(name: String, kind: Kind, address: String)] = [
        ("Local Proxy", .api, "http://127.0.0.1:8317/v1"), ("Yap MLX", .local, "http://127.0.0.1:11434/v1"),
        ("Ollama", .local, "http://localhost:11434/v1"), ("LM Studio", .local, "http://localhost:1234/v1"),
        ("OpenAI", .api, "https://api.openai.com/v1"), ("OpenRouter", .api, "https://openrouter.ai/api/v1"),
        ("Gemini", .api, "https://generativelanguage.googleapis.com/v1beta/openai"),
    ]

    /// The server to call. "Local" must be this Mac, and any other server must be encrypted,
    /// because the names on screen go there.
    public func server() throws -> URL {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)), let host = url.host?.lowercased(),
              let scheme = url.scheme?.lowercased(), url.user == nil, url.password == nil, url.query == nil, url.fragment == nil
        else { throw BrainError("That server address is not valid.") }
        let here = ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
        if kind == .local, !here { throw BrainError("A local model must run on this Mac, at localhost.") }
        guard scheme == "https" || (scheme == "http" && here) else { throw BrainError("The server address must start with https.") }
        return url
    }

    /// Keys are saved per server, so a key never goes to another one.
    public var keyName: String? { (try? server()).flatMap { u in u.host.map { $0.lowercased() + (u.port.map { ":\($0)" } ?? "") } } }

    /// Three places: two quick ones and a strong one. Quick ones may be the same object when it can answer twice at once.
    public func brains(folder: URL, apps: [String], key: String?) throws -> (fast: Brain, spare: Brain, strong: Brain) {
        switch kind {
        case .claude:
            return (ClaudeSession(model: "claude-sonnet-5-5", quick: true, folder: folder, apps: apps),
                    ClaudeSession(model: "claude-sonnet-5-5", quick: true, folder: folder, apps: apps),
                    ClaudeSession(model: "claude-opus-5-5", quick: false, folder: folder, apps: apps))
        case .chatgpt:
            // At low effort GPT models skipped asked-for steps in live tests. Medium matched Claude at 2 to 6 s a round.
            let quick = CodexSession(model: model, effort: "medium", folder: folder, apps: apps)
            return (quick, quick, CodexSession(model: strong.isEmpty ? model : strong, effort: "high", folder: folder, apps: apps))
        case .local, .api:
            let url = try server()
            if model.trimmingCharacters(in: .whitespaces).isEmpty { throw BrainError("Choose a model first.") }
            let quick = ServerSession(url, model: model, key: key, local: kind == .local, apps: apps)
            return (quick, quick, ServerSession(url, model: strong.isEmpty ? model : strong, key: key, local: kind == .local, apps: apps))
        }
    }
}

/// Turns pieces of a reply into whole lines and leaves out <think> blocks, whose words could look like steps.
struct Reply {
    private var text = "", thinking = false

    mutating func add(_ more: String) -> [String] {
        text += more
        var out: [String] = []
        while let cut = text.firstIndex(of: "\n") {
            if let line = keep(String(text[..<cut])) { out.append(line) }
            text = String(text[text.index(after: cut)...])
        }
        return out
    }

    mutating func end() -> [String] { defer { text = "" }; return text.isEmpty ? [] : keep(text).map { [$0] } ?? [] }

    private mutating func keep(_ line: String) -> String? {
        var rest = line[...], said = "", hid = false
        while true {
            if thinking {
                hid = true
                guard let end = rest.range(of: "</think>") else { break }
                thinking = false; rest = rest[end.upperBound...]
            } else if let start = rest.range(of: "<think>") {
                said += rest[..<start.lowerBound]; thinking = true; rest = rest[start.upperBound...]
            } else if let end = rest.range(of: "</think>") {
                // Some models leave out the opening mark.
                hid = true; said = ""; rest = rest[end.upperBound...]
            } else { said += rest; break }
        }
        return hid && said.trimmingCharacters(in: .whitespaces).isEmpty ? nil : said
    }
}
