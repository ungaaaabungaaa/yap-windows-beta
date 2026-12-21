import Foundation

/// What to do with words from the always-on microphone, before any model sees them.
public enum OpenTalk: Equatable, Sendable {
    case ignore, stop, off, request

    private static let fillers: Set<String> = ["yeah", "yes", "yep", "no", "nope", "ok", "okay", "um", "uh", "hmm", "mm", "mhm", "mm hmm", "uh huh", "oh", "ah",
                                               "so", "and", "well", "right", "alright", "all right", "cool", "nice", "wow", "hello", "hi", "hey", "bye", "thanks", "thank you", "i", "you", "the"]
    private static let stops: Set<String> = ["stop", "stop it", "stop now", "stop that", "cancel", "cancel that", "wait", "wait stop", "never mind", "nevermind", "please stop"]
    private static let offs: Set<String> = ["stop listening", "go to sleep", "hands free off", "turn off hands free", "turn hands free off", "dive stop listening", "osmo dive stop listening", "stop hands free"]
    /// Ending on one of these means the owner is only drawing breath.
    private static let unfinished: Set<String> = ["and", "then", "the", "a", "an", "to", "for", "of", "in", "on", "with", "my", "or", "um", "uh", "so", "also", "called", "from", "at", "into", "because", "but", "that"]

    static func key(_ s: String) -> String {
        s.lowercased().unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : " " }.joined().split(separator: " ").joined(separator: " ")
    }

    public static func kind(_ text: String) -> OpenTalk {
        let k = key(text)
        if k.isEmpty || fillers.contains(k) { return .ignore }
        if offs.contains(k) { return .off }
        return stops.contains(k) ? .stop : .request
    }

    /// How speech recognition writes the name. "Osmo drive" and "Ozmo dive" are the same word misheard.
    private static let name = #"(?i)^\s*(?:(?:hey|hi|okay|ok)[, ]+)?(?:(?:osmo|ozmo|asmo|osmos)[ -]?(?:dive|drive|dyve|dives|died)|dive)"#

    /// Only the name, so the request comes next.
    public static func calls(_ text: String) -> Bool { text.range(of: name + #"[\s,.!?:]*$"#, options: .regularExpression) != nil }

    /// The request after Dive's name. Then there is no doubt who the words are for.
    public static func direct(_ text: String) -> String? {
        guard let r = text.range(of: name + #"\b[,.!?: ]+(?=\S)"#, options: .regularExpression) else { return nil }
        let rest = String(text[r.upperBound...])
        // "Dive into the report" is ordinary speech.
        return rest.range(of: #"(?i)^(in|into|deep|deeper|bar|down)\b"#, options: .regularExpression) == nil ? rest : nil
    }

    /// The owner means the thing under the pointer.
    public static func points(_ text: String) -> Bool {
        text.range(of: #"(?i)\b(this|that|these|those|here|there|pointing|looking at)\b"#, options: .regularExpression) != nil
    }

    /// The owner is changing the work that is running, such as "no, the other one" or "stop, use Safari instead".
    public static func corrects(_ text: String) -> Bool {
        key(text).range(of: #"^((oh|ok|okay|hey|sorry|please|and|but) )*(no|nope|not|stop|wait|hold on|actually|cancel|don t|do not|never mind|nevermind|i mean|i meant|wrong|instead|rather|leave (it|that)|forget (it|that))\b|\binstead\b|\bnot (that|this)( one)?$"#, options: .regularExpression) != nil
    }

    /// The words only make sense after the work that is still running, such as "then send it".
    public static func follows(_ text: String) -> Bool {
        key(text).range(of: #"^(and then|then|after (that|this)|next|when|once)\b"#, options: .regularExpression) != nil
    }

    /// A bare command word such as "open" still needs its object.
    private static let needsObject: Set<String> = ["open", "close", "search", "play", "type", "write", "click", "send", "find", "show", "make", "create", "set", "go", "switch", "scroll", "select",
                                                   "launch", "start", "quit", "delete", "add", "put", "take", "copy", "paste", "read", "turn", "press", "use", "move", "drag", "tell", "ask",
                                                   "email", "remind", "schedule", "summarize", "please", "could", "would", "where", "how", "why", "who"]
    /// A command that ends on one of these, straight after open, launch, switch to or go to, is whole.
    private static let appNames: Set<String> = ["notes", "safari", "chrome", "spotify", "mail", "slack", "finder", "terminal", "messages", "calendar", "music", "photos", "settings", "maps", "xcode",
                                                "zoom", "discord", "notion", "figma", "preview", "reminders", "whatsapp", "brave", "firefox", "arc", "telegram", "youtube", "gmail"]

    private static func opensApp(_ words: [String]) -> Bool {
        let n = words.count
        guard n >= 2, appNames.contains(words[n - 1]) else { return false }
        return ["open", "launch"].contains(words[n - 2]) || (n >= 3 && words[n - 2] == "to" && ["go", "switch"].contains(words[n - 3]))
    }

    /// Seconds of quiet that end a request: long when the sentence is plainly unfinished, short only for a bare "open <app>".
    /// Punctuation from a partial read is a guess, so it never shortens the wait.
    /// Engine treats anything under 1 as a whole request it may start planning, so keep unfinished at 1 or more.
    public static func pause(after text: String) -> Double {
        let words = key(text).split(separator: " ").map(String.init)
        guard let last = words.last else { return 0.8 }
        if unfinished.contains(last) { return 2.2 }
        let tail = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if tail.hasSuffix(",") || tail.hasSuffix("...") || tail.hasSuffix("\u{2026}") || tail.hasSuffix("-") { return 1.6 }
        if needsObject.contains(last) { return 1.6 }
        return opensApp(words) ? 0.6 : 0.8
    }

    /// An open microphone hears other people and videos, so it can refuse a risky step but never approve one.
    public static func refuses(_ text: String) -> Bool {
        ["no", "nope", "no thanks", "don t", "cancel"].contains(key(text)) || kind(text) == .stop
    }
}
