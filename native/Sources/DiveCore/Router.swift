import Foundation

/// Commands that run with no model call. Grammar ported from Freefall
/// (instant.py) and OpenSky (commands.js), both MIT. See NOTICES.md.
public enum Local: Equatable, Sendable {
    case steps([Step])
    case clickLabel(String)
    case clickPointer(count: Int, right: Bool)
    case stop
}

public struct Router {
    private var lastScroll: (at: TimeInterval, lines: Int)?
    public init() {}

    static func strip(_ s: String, _ pattern: String) -> String {
        s.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
    }

    public static func clean(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "’", with: "'")
        while let c = s.last, ".!?,".contains(c) { s.removeLast() }
        return strip(strip(s, #"(?i)^(?:(?:please|hey|okay|ok|can you|could you|now)[, ]+)+"#), #"(?i),? please$"#)
    }

    /// Words that mark a longer task, which belongs to the model.
    private static func tasky(_ s: String) -> Bool {
        s.range(of: #"(?i)\b(and|then|in|into|on|onto|to|with|for|from|at|about|after|before|until|so|that|which|if)\b|[,;:!?]"#,
                options: .regularExpression) != nil
    }

    private static let fixed: [String: [String]] = [
        "next tab": ["ctrl", "tab"], "previous tab": ["ctrl", "shift", "tab"], "new tab": ["cmd", "t"],
        "zoom in": ["cmd", "="], "zoom out": ["cmd", "-"], "copy": ["cmd", "c"], "paste": ["cmd", "v"],
        "undo": ["cmd", "z"], "redo": ["cmd", "shift", "z"], "select all": ["cmd", "a"],
        "page down": ["pagedown"], "page up": ["pageup"],
    ]

    public mutating func match(_ raw: String, now: TimeInterval) -> Local? {
        let text = Self.clean(raw), low = text.lowercased()
        guard !text.isEmpty else { return nil }
        if ["stop", "cancel", "stop it", "never mind", "nevermind"].contains(low) { return .stop }
        func rest(_ verb: String) -> String? {
            low.hasPrefix(verb + " ") ? String(text.dropFirst(verb.count + 1)).trimmingCharacters(in: .whitespaces) : nil
        }
        if let last = lastScroll, now - last.at < 15 {
            let half = ["a little more", "a bit more", "little more"].contains(low)
            if half || ["again", "more", "scroll more"].contains(low) {
                lastScroll = (now, last.lines)
                return .steps([.scroll(half && abs(last.lines) > 1 ? last.lines / 2 : last.lines)])
            }
        }
        let gliding = ["keep scrolling", "start scrolling", "scroll slowly", "scroll down slowly", "slowly scroll down", "auto scroll", "autoscroll", "scroll continuously", "keep scrolling down", "start scrolling down", "scroll through this", "scroll through the page", "scroll through this page", "continue scrolling"]
        if gliding.contains(low) || (low == "keep going" && lastScroll.map { now - $0.at < 15 } == true) { return .steps([.glide(down: true, toEnd: false)]) }
        if ["keep scrolling up", "start scrolling up", "scroll up slowly"].contains(low) { return .steps([.glide(down: false, toEnd: false)]) }
        if low.range(of: #"^(scroll|go) (all the way )?(down )?to the (very )?(bottom|end)( of (the|this) page)?$|^scroll all the way down$"#, options: .regularExpression) != nil { return .steps([.glide(down: true, toEnd: true)]) }
        if low.range(of: #"^(scroll|go) (all the way )?(back )?(up )?to the (very )?top( of (the|this) page)?$|^scroll all the way up$"#, options: .regularExpression) != nil { return .steps([.glide(down: false, toEnd: true)]) }
        if low.range(of: #"^(open|show)( me)?( the| my)? notifications?( cent(er|re))?$"#, options: .regularExpression) != nil { return .steps([.notifications]) }
        if let what = rest("scroll")?.lowercased() {
            let words = what.split(separator: " ").map(String.init)
            let amounts = ["": 12, "more": 12, "a little": 4, "a bit": 4, "a little bit": 4, "a lot": 40]
            guard let way = words.first, way == "up" || way == "down",
                  let amount = amounts[words.dropFirst().joined(separator: " ")] else { return nil }
            let lines = way == "down" ? amount : -amount
            lastScroll = (now, lines)
            return .steps([.scroll(lines)])
        }
        lastScroll = nil
        if let keys = Self.fixed[low] { return .steps([.key(keys)]) }
        if let key = rest("press"), let keys = Keys.parse(Self.strip(key, #"(?i)^the "#)) { return .steps([.key(keys)]) }
        if let web = Sites.match(text) { return .steps([web]) }
        if let name = rest("open") {
            let app = Self.strip(name, #"(?i)^(the|my) | (app|application)$"#)
            guard app.split(separator: " ").count <= 4, !Self.tasky(app),
                  !["it", "this", "tab", "window", "new tab", "a new tab"].contains(app.lowercased()) else { return nil }
            return .steps([.open(app)])
        }
        if let body = rest("type") {
            if let quoted = Step.unquote(body) { return .steps([.type(nil, quoted)]) }
            let article = body.range(of: #"(?i)^(a|an|the|my|some|this|that)\b"#, options: .regularExpression) != nil
            return article || Self.tasky(body) ? nil : .steps([.type(nil, body)])
        }
        switch low {
        case "click", "click here", "click it", "click that", "click this", "click on this", "click on that", "click there": return .clickPointer(count: 1, right: false)
        case "double click", "double-click": return .clickPointer(count: 2, right: false)
        case "right click", "right-click": return .clickPointer(count: 1, right: true)
        default: break
        }
        for verb in ["click on", "click", "tap", "press", "hit", "choose", "select"] {
            if let label = rest(verb) { return .clickLabel(label) }
        }
        return nil
    }

    static func key(_ s: String) -> String {
        s.lowercased().unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : " " }.joined()
            .split(separator: " ").map { digits[String($0)] ?? String($0) }.joined(separator: " ")
    }
    /// Speech writes "seven" where a button may be named "7".
    private static let digits = ["zero": "0", "one": "1", "two": "2", "three": "3", "four": "4", "five": "5",
                                 "six": "6", "seven": "7", "eight": "8", "nine": "9", "ten": "10"]

    /// Only a single exact match clicks locally. Two matches go to the model.
    public static func find(_ spoken: String, in targets: [Target]) -> Int? {
        let full = key(spoken), noArticle = strip(full, #"^the "#)
        let bare = strip(noArticle, #" (button|link|tab|checkbox|box|icon|menu|field)$"#)
        for wanted in [full, noArticle, bare] where !wanted.isEmpty {
            let hits = targets.indices.filter { key(targets[$0].label) == wanted }
            if hits.count == 1 { return hits[0] }
            if hits.count > 1 { return nil }
        }
        return nil
    }
}
