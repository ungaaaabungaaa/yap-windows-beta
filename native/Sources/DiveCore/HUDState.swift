import Foundation

/// What the floating overlay shows, read from the Engine. A value, so the app can draw any state in a test picture.
public struct HUDState: Equatable, Sendable {
    public enum Phase: Equatable, Sendable { case listening, handsFree, working, question, stopped, message }
    public struct Line: Equatable, Identifiable, Sendable {
        public let id: Int, text: String
        public init(id: Int, text: String) { self.id = id; self.text = text }
    }
    public var status: String
    public var question: String?
    public var listening: Bool
    public var handsFree: Bool
    public var running: Bool
    public var rows: [Line]

    public init(status: String, question: String? = nil, listening: Bool = false, handsFree: Bool = false, running: Bool = false, rows: [Line] = []) {
        self.status = status; self.question = question; self.listening = listening; self.handsFree = handsFree; self.running = running; self.rows = rows
    }

    /// A question always wins, since it waits for the owner. Then the open key, then work in progress.
    public var phase: Phase {
        if question != nil { return .question }
        if listening { return .listening }
        if running { return .working }
        if status == "Stopped" { return .stopped }
        if handsFree, status.hasPrefix("Hands-free") || status == "Yes?" { return .handsFree }
        return .message
    }

    /// The main line. The bare "Listening" becomes an ellipsis until words arrive.
    public var title: String { phase == .listening && status == "Listening" ? "Listening…" : status }

    /// The main line as the overlay draws it. Replies and work lines are fitted to 15 words; a question and
    /// the owner's own words while listening are never shortened.
    public var shown: String { phase == .message || phase == .working ? fits(title, words: 15) : title }

    /// The small line under the main one. Nil when the main line says it all.
    public var hint: String? {
        switch phase {
        case .listening: status == "Listening" ? "Release right ⌥ to send" : nil
        case .handsFree: status.hasPrefix("Hands-free paused") || status.hasPrefix("Hands-free off") ? nil : "Say “stop listening” to end"
        default: nil
        }
    }
}
