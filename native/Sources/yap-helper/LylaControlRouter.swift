// Portions adapted from Glide (https://github.com/wrong-nebula/glide),
// Copyright (c) 2026 wrong-nebula, licensed under the MIT License.

import Foundation
import os

/// Tier-0 zero-LLM, sub-millisecond deterministic local command router for LYLA Computer Control.
/// Handles scroll/navigation, editing chords, window tiling, repeat-last-action, Spotlight/app launch,
/// Apple Shortcuts, `raycast://` deeplinks, click/menu targeting, and emergency stop/confirmation.
final class LylaControlRouter: @unchecked Sendable {
    private struct State {
        var lastScrollDirection: LylaScrollDirection = .down
        var lastScrollAmount: Int = 6
        var lastAction: LylaControlAction?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())
    static let maxChainedCommands = 4

    func reset() {
        lock.withLock { st in
            st.lastScrollDirection = .down
            st.lastScrollAmount = 6
            st.lastAction = nil
        }
    }

    /// Routes a spoken or text utterance into one or more deterministic `LylaControlAction`s.
    /// Returns `nil` when the utterance is not a recognized local computer-control command so
    /// ordinary speech or escalation paths remain untouched.
    func route(_ rawInput: String) -> [LylaControlAction]? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 512 else { return nil }

        // Direct raycast:// deeplink before punctuation stripping alters query/path characters.
        if trimmed.lowercased().hasPrefix("raycast://") {
            return remember([.raycast(trimmed)])
        }

        let cleaned = stripPoliteness(trimmed)
        guard !cleaned.isEmpty else { return nil }
        let lower = cleaned.lowercased()

        // 1. Emergency stop & confirmation responses (never recorded as repeatable lastAction).
        if Self.stopPhrases.contains(lower) {
            return [.stop]
        }
        if Self.confirmPhrases.contains(lower) {
            return [.confirmPending]
        }
        if Self.denyPhrases.contains(lower) {
            return [.denyPending]
        }

        // 2. Repeat last action & relative scroll nudges.
        if Self.repeatPhrases.contains(lower) {
            let last = lock.withLock { $0.lastAction }
            guard let last, !last.isControlMeta else { return nil }
            return [last]
        }
        if Self.nudgeMorePhrases.contains(lower) {
            let (dir, amt) = lock.withLock { ($0.lastScrollDirection, max(2, $0.lastScrollAmount / 2)) }
            return remember([.scroll(direction: dir, amount: amt)])
        }

        // 3. Chained simple commands joined by " then " / ", then " (bounded to prevent abuse).
        if lower.contains(" then ") {
            let normalizedChain = cleaned.replacingOccurrences(
                of: #"(?:,\s*|\s+)then\s+"#, with: " then ", options: [.regularExpression, .caseInsensitive]
            )
            let parts = normalizedChain.components(separatedBy: " then ")
            guard parts.count >= 2, parts.count <= Self.maxChainedCommands else { return nil }
            var collected: [LylaControlAction] = []
            for part in parts {
                let piece = stripPoliteness(part)
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: ",")))
                guard let single = routeSingle(piece, original: piece), !single.isControlMeta else {
                    return nil
                }
                collected.append(single)
            }
            return collected.isEmpty ? nil : remember(collected)
        }

        if let action = routeSingle(cleaned, original: trimmed) {
            return remember([action])
        }
        return nil
    }

    private func routeSingle(_ cleaned: String, original: String) -> LylaControlAction? {
        let lower = cleaned.lowercased()
        guard !lower.isEmpty else { return nil }

        // Scroll (English + multilingual shortcuts, 0 tokens, 0 screenshots).
        if let amount = parseScrollAmount(lower, prefixes: Self.scrollDownPhrases) {
            lock.withLock {
                $0.lastScrollDirection = .down
                $0.lastScrollAmount = amount
            }
            return .scroll(direction: .down, amount: amount)
        }
        if let amount = parseScrollAmount(lower, prefixes: Self.scrollUpPhrases) {
            lock.withLock {
                $0.lastScrollDirection = .up
                $0.lastScrollAmount = amount
            }
            return .scroll(direction: .up, amount: amount)
        }
        if let amount = parseScrollAmount(lower, prefixes: ["scroll left"]) {
            lock.withLock { $0.lastScrollDirection = .left; $0.lastScrollAmount = amount }
            return .scroll(direction: .left, amount: amount)
        }
        if let amount = parseScrollAmount(lower, prefixes: ["scroll right"]) {
            lock.withLock { $0.lastScrollDirection = .right; $0.lastScrollAmount = amount }
            return .scroll(direction: .right, amount: amount)
        }

        // Instant navigation, browser, and editing chords.
        if let chord = Self.instantChords[lower] {
            return .press(chord)
        }

        // Raycast shortcuts & deeplinks.
        if lower == "open raycast" || lower == "raycast" {
            return .openApp("Raycast")
        }
        if lower.hasPrefix("raycast://") {
            return .raycast(cleaned)
        }
        if lower == "confetti" || lower == "raycast confetti" {
            return .raycast("raycast://confetti")
        }
        if lower == "clipboard history" || lower == "open clipboard" || lower == "raycast clipboard" {
            return .raycast("raycast://extensions/raycast/clipboard-history/clipboard-history")
        }

        // Spotlight search.
        if lower == "spotlight" || lower == "open spotlight" {
            return .spotlight("")
        }
        for prefix in ["spotlight ", "search spotlight for ", "spotlight search "] {
            if lower.hasPrefix(prefix) {
                let query = String(cleaned.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !query.isEmpty { return .spotlight(query) }
            }
        }

        // Apple Shortcuts.
        for prefix in ["run shortcut ", "run apple shortcut ", "shortcut "] {
            if lower.hasPrefix(prefix) {
                let name = String(cleaned.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, name.split(separator: " ").count <= 5 else { continue }
                if prefix == "shortcut " {
                    let firstWord = name.split(separator: " ").first.map { String($0).lowercased() } ?? ""
                    if Self.proseLeadWords.contains(firstWord) { continue }
                }
                return .shortcut(name, input: nil)
            }
        }

        // Natural window tiling ("put Safari on the left half", "tile right", "maximize").
        if let tile = parseNaturalTile(lower, original: cleaned) {
            return tile
        }

        // App launch / focus ("open Safari", "launch Terminal", "switch to Xcode").
        for prefix in ["open ", "launch "] {
            if lower.hasPrefix(prefix) {
                let target = String(cleaned.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !target.isEmpty else { return nil }
                if target.lowercased().hasPrefix("raycast://") { return .raycast(target) }
                if target.lowercased().hasPrefix("http://") || target.lowercased().hasPrefix("https://") {
                    return .openURL(target)
                }
                // Guard against multi-clause or prose sentences masquerading as an app name.
                guard isPlausibleAppTarget(target) else { return nil }
                return .openApp(target)
            }
        }
        for prefix in ["switch to ", "focus ", "go to app "] {
            if lower.hasPrefix(prefix) {
                let target = String(cleaned.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                guard isPlausibleAppTarget(target) else { return nil }
                return .focusApp(target)
            }
        }

        // Click / press target via T1 AXLiveCache ("click the Send button", "click #4").
        for prefix in ["click ", "tap ", "press button "] {
            if lower.hasPrefix(prefix) {
                let rawTarget = String(cleaned.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                guard !rawTarget.isEmpty else { return nil }
                if rawTarget.hasPrefix("#"), let num = Int(rawTarget.dropFirst()), num > 0 {
                    return .clickIndex(num, clicks: 1)
                }
                let parts = rawTarget.split(separator: " ")
                if parts.count == 2, let x = Double(parts[0]), let y = Double(parts[1]) {
                    return .clickPoint(x: x, y: y, clicks: 1, button: "left")
                }
                let target = cleanTargetNoun(rawTarget)
                if isPlausibleClickLabel(target, raw: rawTarget) {
                    return .clickLabel(target)
                }
                return nil
            }
        }

        // Menu bar targeting ("menu File > Export", "select menu Export").
        for prefix in ["menu ", "select menu ", "open menu "] {
            if lower.hasPrefix(prefix) {
                let rawPath = String(cleaned.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                let segments = rawPath.components(separatedBy: ">")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                if !segments.isEmpty, segments.allSatisfy({ $0.split(separator: " ").count <= 4 }) {
                    return .menu(segments)
                }
            }
        }

        // Strict explicit DSL commands only (never fall through to loose prose verbs).
        if let parsed = parseStrictDSL(cleaned) {
            return parsed
        }
        _ = original
        return nil
    }

    func stripPoliteness(_ input: String) -> String {
        var out = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefixes = [
            #"^(?:hey|hi|ok|okay)[,\s]+l[yi]la[,.\s:!?\-]+"#,
            #"^(?:um|uh|er|ah|like|so|well|actually)[,\s]+"#,
            #"^(?:can|could|would|will)\s+you\s+(?:please\s+)?"#,
            #"^please\s+"#,
            #"^go\s+ahead\s+and\s+"#,
            #"^just\s+"#,
            #"^i\s+want\s+you\s+to\s+"#,
            #"^(?:um|uh|er|ah)[,\s]+"#,
        ]
        for pattern in prefixes {
            out = out.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        out = out.replacingOccurrences(of: #"[?!.。！？]+$"#, with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: #"\s+please$"#, with: "", options: [.regularExpression, .caseInsensitive])
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func cleanTargetNoun(_ input: String) -> String {
        var out = input.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: "\"'")))
        out = out.replacingOccurrences(of: #"^(?:the|a|an)\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
        out = out.replacingOccurrences(
            of: #"\s+(?:button|icon|link|tab|field|menu|item|checkbox|toggle)$"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func parseNaturalTile(_ lower: String, original: String) -> LylaControlAction? {
        let hasTileVerb = lower.hasPrefix("put ") || lower.hasPrefix("move ")
            || lower.hasPrefix("snap ") || lower.hasPrefix("tile ")
        for (phrase, layout) in Self.layoutAliases {
            if lower == phrase {
                return .tile(app: nil, layout: layout)
            }
            guard hasTileVerb else { continue }
            if lower.contains(" on the \(phrase)") || lower.contains(" in the \(phrase)")
                || lower.contains(" to the \(phrase)") || lower.contains(" to \(phrase)")
            {
                let prefix = original.replacingOccurrences(
                    of: #"(?i)^(?:put|move|snap|tile)\s+"#, with: "", options: .regularExpression
                )
                let escaped = NSRegularExpression.escapedPattern(for: phrase)
                if let range = prefix.range(
                    of: #"(?i)\s+(?:on|in|to)\s+(?:the\s+)?"# + escaped + #"$"#,
                    options: .regularExpression
                ) {
                    let app = String(prefix[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                    let generic: Set<String> = ["", "this", "it", "window", "this window", "current window"]
                    if generic.contains(app.lowercased()) {
                        return .tile(app: nil, layout: layout)
                    }
                    guard isPlausibleAppTarget(app) else { return nil }
                    return .tile(app: app, layout: layout)
                }
            }
        }
        return nil
    }

    private func parseScrollAmount(_ lower: String, prefixes: [String]) -> Int? {
        for prefix in prefixes {
            if lower == prefix { return 6 }
            guard lower.hasPrefix(prefix + " ") else { continue }
            let rest = String(lower.dropFirst(prefix.count + 1)).trimmingCharacters(in: .whitespaces)
            if let num = Int(rest), num >= 1, num <= 50 { return num }
            if Self.largeScrollModifiers.contains(rest) { return 14 }
            if Self.smallScrollModifiers.contains(rest) { return 3 }
            if Self.normalScrollModifiers.contains(rest) { return 6 }
        }
        return nil
    }

    private func isPlausibleAppTarget(_ target: String) -> Bool {
        let words = target.split(separator: " ")
        guard !words.isEmpty, words.count <= 4 else { return false }
        let first = words[0].lowercased()
        if Self.proseLeadWords.contains(first) { return false }
        let lower = " \(target.lowercased()) "
        if Self.proseClauseMarkers.contains(where: { lower.contains($0) }) { return false }
        return true
    }

    private func isPlausibleClickLabel(_ target: String, raw: String) -> Bool {
        guard !target.isEmpty else { return false }
        let words = target.split(separator: " ")
        guard words.count <= 4 else { return false }
        let lowerTarget = target.lowercased()
        if Self.genericClickNouns.contains(lowerTarget) { return false }
        let paddedRaw = " \(raw.lowercased()) "
        if Self.proseClauseMarkers.contains(where: { paddedRaw.contains($0) }) { return false }
        return true
    }

    private func parseStrictDSL(_ cleaned: String) -> LylaControlAction? {
        let lower = cleaned.lowercased()
        // Explicit `press cmd+shift+p` only if it parses as a real keyboard chord.
        if lower.hasPrefix("press ") {
            let chord = String(cleaned.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !chord.contains(" "), LylaControlExecutor.parseChord(chord) != nil {
                return .press(chord)
            }
            return nil
        }
        // Explicit `tile ...` DSL (strictly validated against `LylaWindowTile`).
        if lower.hasPrefix("tile ") {
            return LylaControlAction.parse(line: cleaned)
        }
        // Explicit `open_url <url>` DSL.
        if lower.hasPrefix("open_url ") {
            return LylaControlAction.parse(line: cleaned)
        }
        // Explicit `doubleclick #N` / `rightclick x y` / `doubleclick x y` DSL.
        if lower.hasPrefix("doubleclick ") || lower.hasPrefix("rightclick ") {
            if let action = LylaControlAction.parse(line: cleaned) {
                switch action {
                case .clickIndex, .clickPoint: return action
                default: return nil
                }
            }
            return nil
        }
        // Explicit quoted `type "..."` DSL (never match prose starting with "type ...").
        if lower.hasPrefix("type \"") && cleaned.hasSuffix("\"") && cleaned.count >= 7 {
            return LylaControlAction.parse(line: cleaned)
        }
        return nil
    }

    private func remember(_ actions: [LylaControlAction]) -> [LylaControlAction] {
        if let last = actions.last, !last.isControlMeta {
            lock.withLock { $0.lastAction = last }
        }
        return actions
    }

    // MARK: - Static Phrase Tables

    private static let stopPhrases: Set<String> = [
        "stop", "cancel", "abort", "halt", "stop that", "never mind", "nevermind", "emergency stop",
    ]

    private static let confirmPhrases: Set<String> = [
        "confirm", "allow", "allow once", "approve", "yes allow", "yes confirm", "go ahead",
    ]

    private static let denyPhrases: Set<String> = [
        "deny", "reject", "don't do that", "do not allow",
    ]

    private static let repeatPhrases: Set<String> = [
        "again", "repeat", "do that again", "one more time", "more",
    ]

    private static let nudgeMorePhrases: Set<String> = [
        "a little more", "bit more", "slightly more",
    ]

    private static let largeScrollModifiers: Set<String> = [
        "a lot", "far", "fast", "way down", "way up", "more", "quickly", "further",
    ]

    private static let smallScrollModifiers: Set<String> = [
        "a little", "a bit", "slightly", "slowly", "a little bit", "some",
    ]

    private static let normalScrollModifiers: Set<String> = [
        "once", "again", "please",
    ]

    private static let proseLeadWords: Set<String> = [
        "a", "an", "the", "to", "for", "in", "on", "at", "with", "about", "from", "of",
        "up", "out", "our", "my", "your", "their", "this", "that", "these", "those",
        "it", "them", "some", "into", "over", "under", "more", "less",
    ]

    private static let proseClauseMarkers: [String] = [
        " in the ", " on the ", " at the ", " from the ", " for the ", " with the ",
        " when ", " before ", " after ", " because ", " while ", " that ", " which ",
        " later ", " tomorrow ", " today ", " yesterday ", " next week ",
        " monday ", " tuesday ", " wednesday ", " thursday ", " friday ",
    ]

    private static let genericClickNouns: Set<String> = [
        "button", "link", "icon", "field", "tab", "menu", "item", "checkbox", "toggle",
        "it", "this", "that", "here", "there", "one",
    ]

    private static let scrollDownPhrases: [String] = [
        "scroll down", "page down", "desplázate hacia abajo", "向下滚动",
        "下にスクロール", "아래로 스크롤", "مرر للأسفل", "sogeza chini",
        "fais défiler vers le bas", "nach unten scrollen",
    ]

    private static let scrollUpPhrases: [String] = [
        "scroll up", "page up", "desplázate hacia arriba", "向上滚动",
        "上にスクロール", "위로 스크롤", "مرر للأعلى",
        "fais défiler vers le haut", "nach oben scrollen",
    ]

    private static let instantChords: [String: String] = [
        "next tab": "ctrl+tab",
        "previous tab": "ctrl+shift+tab",
        "prev tab": "ctrl+shift+tab",
        "new tab": "cmd+t",
        "reopen tab": "cmd+shift+t",
        "reload": "cmd+r",
        "reload page": "cmd+r",
        "reload the page": "cmd+r",
        "refresh": "cmd+r",
        "refresh page": "cmd+r",
        "refresh the page": "cmd+r",
        "go back": "cmd+[",
        "go forward": "cmd+]",
        "zoom in": "cmd+=",
        "zoom out": "cmd+-",
        "reset zoom": "cmd+0",
        "copy": "cmd+c",
        "paste": "cmd+v",
        "cut": "cmd+x",
        "undo": "cmd+z",
        "redo": "cmd+shift+z",
        "select all": "cmd+a",
        "bold": "cmd+b",
        "make it bold": "cmd+b",
        "italic": "cmd+i",
        "underline": "cmd+u",
        "bigger": "cmd+=",
        "make it bigger": "cmd+=",
        "smaller": "cmd+-",
        "save": "cmd+s",
        "find": "cmd+f",
        "find on page": "cmd+f",
        "search page": "cmd+f",
        "minimize": "cmd+m",
        "minimize window": "cmd+m",
        "hide": "cmd+h",
        "hide app": "cmd+h",
        "switch app": "cmd+tab",
        "top of page": "cmd+up",
        "scroll to top": "cmd+up",
        "scroll to the top": "cmd+up",
        "go to top": "cmd+up",
        "bottom of page": "cmd+down",
        "scroll to bottom": "cmd+down",
        "scroll to the bottom": "cmd+down",
        "go to bottom": "cmd+down",
        "close window": "cmd+w",
        "close tab": "cmd+w",
        "quit app": "cmd+q",
    ]

    private static let layoutAliases: [(String, LylaWindowTile)] = [
        ("top left", .topLeft), ("upper left", .topLeft),
        ("top right", .topRight), ("upper right", .topRight),
        ("bottom left", .bottomLeft), ("lower left", .bottomLeft),
        ("bottom right", .bottomRight), ("lower right", .bottomRight),
        ("left two thirds", .leftTwoThirds), ("right two thirds", .rightTwoThirds),
        ("left third", .leftThird), ("center third", .centerThird), ("right third", .rightThird),
        ("left half", .left), ("right half", .right), ("top half", .top), ("bottom half", .bottom),
        ("almost maximize", .almostMaximize), ("maximize", .maximize), ("maximize window", .maximize),
        ("full screen", .maximize), ("next display", .nextDisplay), ("other monitor", .nextDisplay),
        ("other screen", .nextDisplay), ("center window", .center), ("center", .center),
        ("tile left", .left), ("tile right", .right), ("snap left", .left), ("snap right", .right),
        ("move left", .left), ("move right", .right),
    ]
}
