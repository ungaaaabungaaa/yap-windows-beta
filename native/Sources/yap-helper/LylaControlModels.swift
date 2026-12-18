// Portions adapted from Glide (https://github.com/wrong-nebula/glide),
// Copyright (c) 2026 wrong-nebula, licensed under the MIT License.

import Foundation

/// Delegation mode for opt-in LYLA Computer Control (Beta).
/// Defaults to `.assist` so navigation, scrolling, window tiling, and app launches run
/// immediately at T0–T2 while clicks, typing, and risky shortcuts require explicit approval.
enum LylaControlMode: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Observes and reports only; never injects OS input.
    case guide
    /// Asks confirmation before every OS input action.
    case review
    /// Auto-runs safe scroll, window tiling, navigation, and app/Shortcut/Raycast opens; confirms clicks & typing.
    case assist
    /// Prefers background `AXPress` / PID-targeted actions without hijacking the cursor; gates risky actions.
    case background
    /// Full local control with deterministic `LylaSafetyGate` blocking/confirmation on risky actions.
    case drive
    /// Resolves and evaluates actions without injecting OS input.
    case dryRun = "dry-run"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .guide: return "Guide"
        case .review: return "Review"
        case .assist: return "Assist"
        case .background: return "Background"
        case .drive: return "Drive"
        case .dryRun: return "Dry Run"
        }
    }

    var shortDescription: String {
        switch self {
        case .guide: return "Read-only — never injects input"
        case .review: return "Confirm every action before running"
        case .assist: return "Auto-scroll, tile & open; confirm clicks and typing"
        case .background: return "Prefer background AXPress without moving the cursor"
        case .drive: return "Full local control with SafetyGate on risky actions"
        case .dryRun: return "Simulate routing & safety checks without input"
        }
    }

    var allowsInputInjection: Bool {
        switch self {
        case .guide, .dryRun: return false
        case .review, .assist, .background, .drive: return true
        }
    }
}

/// Escalation tier at which a LYLA Computer Control command was resolved.
enum LylaControlTier: Int, Codable, Sendable, Comparable {
    /// `<5 ms`, 0 tokens: deterministic local grammar, chords, window tiling, repeats.
    case localRouter = 0
    /// `~5–16 ms`, 0 tokens: push-based `AXLiveCache` control & menu-bar resolution + background `AXPress`.
    case accessibility = 1
    /// Deterministic macOS bridge: app launch/focus, Spotlight, Apple Shortcuts, Raycast deeplinks.
    case macOSBridge = 2
    /// `ScreenCaptureKit` (excluding password managers) + Apple Vision OCR + frame diffing.
    case visionOCR = 3
    /// Compact delta-only AX/OCR digest into Yap's local LLM (e.g. Gemma 4 E2B).
    case localLLM = 4

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var label: String {
        switch self {
        case .localRouter: return "T0 Local Router"
        case .accessibility: return "T1 AX Live Cache"
        case .macOSBridge: return "T2 macOS Bridge"
        case .visionOCR: return "T3 Vision OCR"
        case .localLLM: return "T4 Local LLM"
        }
    }
}

enum LylaScrollDirection: String, Codable, Sendable, Equatable {
    case up, down, left, right
}

enum LylaWindowTile: String, Codable, Sendable, CaseIterable, Equatable {
    case left, right, top, bottom
    case topLeft = "top-left"
    case topRight = "top-right"
    case bottomLeft = "bottom-left"
    case bottomRight = "bottom-right"
    case leftThird = "left-third"
    case centerThird = "center-third"
    case rightThird = "right-third"
    case leftTwoThirds = "left-two-thirds"
    case rightTwoThirds = "right-two-thirds"
    case center, maximize
    case almostMaximize = "almost-maximize"
    case nextDisplay = "next-display"
}

struct LylaScreenRect: Codable, Sendable, Equatable, Hashable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    var midX: Double { x + width / 2.0 }
    var midY: Double { y + height / 2.0 }
    var maxX: Double { x + width }
    var maxY: Double { y + height }
    var isEmpty: Bool { width <= 0 || height <= 0 }

    func contains(x px: Double, y py: Double) -> Bool {
        px >= x && px <= maxX && py >= y && py <= maxY
    }

    func expanded(by margin: Double) -> LylaScreenRect {
        LylaScreenRect(x: x - margin, y: y - margin, width: width + margin * 2, height: height + margin * 2)
    }

    func intersects(_ other: LylaScreenRect) -> Bool {
        !(maxX < other.x || other.maxX < x || maxY < other.y || other.maxY < y)
    }

    func union(_ other: LylaScreenRect) -> LylaScreenRect {
        let minX = min(x, other.x)
        let minY = min(y, other.y)
        return LylaScreenRect(x: minX, y: minY, width: max(maxX, other.maxX) - minX, height: max(maxY, other.maxY) - minY)
    }

    func clamped(to bounds: LylaScreenRect) -> LylaScreenRect {
        let nx = max(bounds.x, min(x, bounds.maxX))
        let ny = max(bounds.y, min(y, bounds.maxY))
        let nx2 = max(nx, min(maxX, bounds.maxX))
        let ny2 = max(ny, min(maxY, bounds.maxY))
        return LylaScreenRect(x: nx, y: ny, width: nx2 - nx, height: ny2 - ny)
    }
}

enum LylaElementSource: String, Codable, Sendable {
    case accessibility
    case menuBar
    case visionOCR
}

struct LylaControlElement: Codable, Sendable, Equatable, Identifiable {
    /// 1-based index for compact digest prompting and `#N` targeting.
    var index: Int
    /// Stable spatial+semantic fingerprint across frames for delta-only AX digests.
    var fingerprint: String
    var role: String
    var label: String
    var value: String?
    var frame: LylaScreenRect
    var source: LylaElementSource
    var isEnabled: Bool
    var isFocused: Bool
    var isSecure: Bool
    var menuPath: [String]?
    var confidence: Double

    var id: String { fingerprint }

    init(
        index: Int = 0,
        fingerprint: String = "",
        role: String,
        label: String,
        value: String? = nil,
        frame: LylaScreenRect,
        source: LylaElementSource,
        isEnabled: Bool = true,
        isFocused: Bool = false,
        isSecure: Bool = false,
        menuPath: [String]? = nil,
        confidence: Double = 1.0
    ) {
        self.index = index
        self.role = role
        self.label = label
        self.value = isSecure ? nil : value
        self.frame = frame
        self.source = source
        self.isEnabled = isEnabled
        self.isFocused = isFocused
        self.isSecure = isSecure
        self.menuPath = menuPath
        self.confidence = confidence
        if fingerprint.isEmpty {
            let rx = Int((frame.x / 8.0).rounded())
            let ry = Int((frame.y / 8.0).rounded())
            self.fingerprint = "\(source.rawValue):\(role):\(label.prefix(40)):\(rx),\(ry)"
        } else {
            self.fingerprint = fingerprint
        }
    }

    var compactRole: String {
        switch role {
        case "AXButton": return "btn"
        case "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox": return "input"
        case "AXSecureTextField": return "password"
        case "AXLink": return "link"
        case "AXMenuItem": return "menu"
        case "AXCheckBox": return "check"
        case "AXRadioButton": return "radio"
        case "AXPopUpButton", "AXMenuButton": return "select"
        case "AXTab", "AXRadioGroup": return "tab"
        case "AXStaticText": return "text"
        case "AXSlider": return "slider"
        case "AXCell", "AXRow": return "row"
        case "AXImage": return "img"
        case "AXSwitch", "AXToggle": return "toggle"
        default:
            return role.replacingOccurrences(of: "AX", with: "").lowercased()
        }
    }

    /// Ultra-compact single-line digest (~8–14 tokens/node) for T4 local LLM escalation.
    /// Never emits the value of a secure/password field.
    func compactLine() -> String {
        var out = "[\(index)] \(compactRole)"
        let cleanLabel = label.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        if !cleanLabel.isEmpty {
            out += " \"\(cleanLabel.prefix(64))\""
        }
        if !isSecure, let val = value, !val.isEmpty, val != cleanLabel {
            let cleanVal = val.replacingOccurrences(of: "\n", with: " ").prefix(48)
            out += " val=\"\(cleanVal)\""
        }
        if isFocused { out += " *focus" }
        if !isEnabled { out += " !disabled" }
        if isSecure { out += " !secure" }
        out += " (\(Int(frame.midX.rounded())),\(Int(frame.midY.rounded())))"
        return out
    }
}

struct LylaControlSnapshot: Codable, Sendable {
    var timestamp: Date
    var appName: String
    var bundleIdentifier: String?
    var pid: Int32
    var windowTitle: String
    var displayBounds: LylaScreenRect
    var scaleFactor: Double
    var elements: [LylaControlElement]
    var frameHash: UInt64?
    var tileHashes: [UInt64]?
    var changedRegions: [LylaScreenRect]
    var usedOCR: Bool
    var focusedIsSecure: Bool

    init(
        timestamp: Date = Date(),
        appName: String,
        bundleIdentifier: String? = nil,
        pid: Int32 = 0,
        windowTitle: String = "",
        displayBounds: LylaScreenRect = LylaScreenRect(x: 0, y: 0, width: 1440, height: 900),
        scaleFactor: Double = 2.0,
        elements: [LylaControlElement] = [],
        frameHash: UInt64? = nil,
        tileHashes: [UInt64]? = nil,
        changedRegions: [LylaScreenRect] = [],
        usedOCR: Bool = false,
        focusedIsSecure: Bool = false
    ) {
        self.timestamp = timestamp
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.pid = pid
        self.windowTitle = windowTitle
        self.displayBounds = displayBounds
        self.scaleFactor = scaleFactor
        self.elements = elements
        self.frameHash = frameHash
        self.tileHashes = tileHashes
        self.changedRegions = changedRegions
        self.usedOCR = usedOCR
        self.focusedIsSecure = focusedIsSecure
    }

    func element(atIndex index: Int) -> LylaControlElement? {
        elements.first { $0.index == index }
    }

    /// Formats a full compact AX/OCR digest (zero pixels, ~150–450 tokens).
    func compactDigest(maxElements: Int = 90) -> String {
        var lines: [String] = []
        let titlePart = windowTitle.isEmpty ? "" : " — \"\(windowTitle.prefix(80))\""
        lines.append("APP: \(appName)\(titlePart) | \(Int(displayBounds.width))x\(Int(displayBounds.height))")
        if focusedIsSecure {
            lines.append("NOTE: focused field is a password/secure field (blocked)")
        }
        for el in elements.prefix(maxElements) {
            lines.append(el.compactLine())
        }
        if elements.count > maxElements {
            lines.append("... +\(elements.count - maxElements) more controls")
        }
        return lines.joined(separator: "\n")
    }

    /// Formats an incremental delta compared to `previous`, cutting repeated-step prompt tokens by ~70–90%.
    func deltaDigest(from previous: LylaControlSnapshot?, maxElements: Int = 90) -> String {
        guard let prev = previous, prev.appName == appName, prev.windowTitle == windowTitle, prev.pid == pid else {
            return compactDigest(maxElements: maxElements)
        }
        var prevMap: [String: LylaControlElement] = [:]
        prevMap.reserveCapacity(prev.elements.count)
        for el in prev.elements where prevMap[el.fingerprint] == nil {
            prevMap[el.fingerprint] = el
        }
        let currSet = Set(elements.map(\.fingerprint))

        var added: [LylaControlElement] = []
        var changed: [LylaControlElement] = []
        for el in elements {
            if let old = prevMap[el.fingerprint] {
                if old.value != el.value || old.isFocused != el.isFocused
                    || old.isEnabled != el.isEnabled || old.index != el.index
                {
                    changed.append(el)
                }
            } else {
                added.append(el)
            }
        }
        let removedCount = prev.elements.filter { !currSet.contains($0.fingerprint) }.count

        if added.isEmpty && changed.isEmpty && removedCount == 0 {
            return "APP: \(appName) (unchanged, \(elements.count) controls)"
        }
        if added.count + changed.count > max(15, elements.count / 2) {
            return compactDigest(maxElements: maxElements)
        }
        var lines = ["DELTA APP: \(appName) (+\(added.count) ~\(changed.count) -\(removedCount))"]
        for el in (added + changed).prefix(maxElements) {
            lines.append("+ " + el.compactLine())
        }
        return lines.joined(separator: "\n")
    }
}

/// Deterministic action vocabulary shared across T0 router, T1 AX cache, T2 macOS bridge, and T4 LLM DSL.
enum LylaControlAction: Codable, Sendable, Equatable {
    case scroll(direction: LylaScrollDirection, amount: Int)
    case press(String)
    case tile(app: String?, layout: LylaWindowTile)
    case clickLabel(String)
    case clickIndex(Int, clicks: Int = 1)
    case clickPoint(x: Double, y: Double, clicks: Int = 1, button: String = "left")
    case type(String)
    case menu([String])
    case openApp(String)
    case focusApp(String)
    case openURL(String)
    case shortcut(String, input: String?)
    case raycast(String)
    case spotlight(String)
    case stop
    case confirmPending
    case denyPending

    var dslLine: String {
        switch self {
        case .scroll(let dir, let amt): return "scroll \(dir.rawValue) \(amt)"
        case .press(let chord): return "press \(chord)"
        case .tile(let app, let layout):
            if let app, !app.isEmpty { return "tile \"\(app)\" \(layout.rawValue)" }
            return "tile \(layout.rawValue)"
        case .clickLabel(let label): return "click \"\(label)\""
        case .clickIndex(let idx, let clicks): return clicks == 2 ? "doubleclick #\(idx)" : "click #\(idx)"
        case .clickPoint(let x, let y, let clicks, let btn):
            let verb = btn == "right" ? "rightclick" : (clicks == 2 ? "doubleclick" : "click")
            return "\(verb) \(Int(x.rounded())) \(Int(y.rounded()))"
        case .type(let text): return "type \"\(text.replacingOccurrences(of: "\"", with: "\\\""))\""
        case .menu(let path): return "menu \"\(path.joined(separator: " > "))\""
        case .openApp(let app): return "open \"\(app)\""
        case .focusApp(let app): return "focus \"\(app)\""
        case .openURL(let url): return "open_url \(url)"
        case .shortcut(let name, let input):
            if let input, !input.isEmpty { return "shortcut \"\(name)\" \"\(input)\"" }
            return "shortcut \"\(name)\""
        case .raycast(let deeplink): return "raycast \(deeplink)"
        case .spotlight(let query):
            return query.isEmpty ? "spotlight" : "spotlight \"\(query)\""
        case .stop: return "stop"
        case .confirmPending: return "confirm"
        case .denyPending: return "deny"
        }
    }

    var isControlMeta: Bool {
        switch self {
        case .stop, .confirmPending, .denyPending: return true
        default: return false
        }
    }

    var requiresSnapshot: Bool {
        switch self {
        case .clickLabel, .clickIndex, .type, .menu: return true
        default: return false
        }
    }

    var baseTier: LylaControlTier {
        switch self {
        case .scroll, .press, .tile, .stop, .confirmPending, .denyPending:
            return .localRouter
        case .clickLabel, .clickIndex, .clickPoint, .menu, .type:
            return .accessibility
        case .openApp, .focusApp, .openURL, .shortcut, .raycast, .spotlight:
            return .macOSBridge
        }
    }

    /// Parses one compact DSL line (used by both direct commands and T4 local LLM planner output).
    static func parse(line raw: String) -> LylaControlAction? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#"), !trimmed.hasPrefix("//"), !trimmed.hasPrefix("```") else {
            return nil
        }
        let cleaned = trimmed.replacingOccurrences(of: #"^(?:[-*•]\s+|\d+\.\s+)"#, with: "", options: .regularExpression)
        let tokens = tokenize(cleaned)
        guard let verb = tokens.first?.lowercased() else { return nil }
        let rest = Array(tokens.dropFirst())
        let tail = stripFirstWord(from: cleaned)

        switch verb {
        case "click", "tap":
            return parseClick(rest, clicks: 1, button: "left")
        case "doubleclick", "dblclick", "double-click":
            return parseClick(rest, clicks: 2, button: "left")
        case "rightclick", "right-click":
            return parseClick(rest, clicks: 1, button: "right")
        case "type", "type:":
            let text = rest.count == 1 ? rest[0] : unquote(tail)
            return text.isEmpty ? nil : .type(text)
        case "press", "key", "hotkey":
            guard !rest.isEmpty else { return nil }
            return .press(rest.joined(separator: "+").lowercased())
        case "scroll":
            guard let dir = rest.first.flatMap({ LylaScrollDirection(rawValue: $0.lowercased()) }) else { return nil }
            let amt = rest.count >= 2 ? (Int(rest[1]) ?? 6) : 6
            return .scroll(direction: dir, amount: max(1, min(amt, 50)))
        case "open", "launch":
            let target = rest.count == 1 ? rest[0] : unquote(tail)
            guard !target.isEmpty else { return nil }
            if target.lowercased().hasPrefix("raycast://") { return .raycast(target) }
            if target.lowercased().hasPrefix("http://") || target.lowercased().hasPrefix("https://") {
                return .openURL(target)
            }
            return .openApp(target)
        case "open_url", "url":
            let target = rest.first ?? unquote(tail)
            return target.isEmpty ? nil : .openURL(target)
        case "focus", "activate":
            let target = rest.count == 1 ? rest[0] : unquote(tail)
            return target.isEmpty ? nil : .focusApp(target)
        case "menu":
            let rawPath = rest.count == 1 ? rest[0] : unquote(tail)
            let parts = rawPath.components(separatedBy: ">")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            return parts.isEmpty ? nil : .menu(parts)
        case "tile", "window":
            if rest.count == 1, let layout = LylaWindowTile(rawValue: rest[0].lowercased()) {
                return .tile(app: nil, layout: layout)
            }
            if rest.count >= 2, let layout = LylaWindowTile(rawValue: rest.last!.lowercased()) {
                let app = rest.dropLast().joined(separator: " ")
                return .tile(app: app.isEmpty ? nil : app, layout: layout)
            }
            return nil
        case "shortcut":
            guard let name = rest.first, !name.isEmpty else { return nil }
            let input = rest.count >= 2 ? rest.dropFirst().joined(separator: " ") : nil
            return .shortcut(name, input: input)
        case "raycast":
            let target = rest.first ?? unquote(tail)
            return target.isEmpty ? nil : .raycast(target)
        case "spotlight":
            let query = rest.isEmpty ? "" : (rest.count == 1 ? rest[0] : unquote(tail))
            return .spotlight(query)
        case "stop", "cancel", "abort":
            return rest.isEmpty ? .stop : nil
        default:
            return nil
        }
    }

    private static func parseClick(_ rest: [String], clicks: Int, button: String) -> LylaControlAction? {
        guard !rest.isEmpty else { return nil }
        if rest.count == 1 {
            let tok = rest[0]
            if tok.hasPrefix("#"), let idx = Int(tok.dropFirst()), idx > 0 {
                return .clickIndex(idx, clicks: clicks)
            }
            if let idx = Int(tok), idx > 0 {
                return .clickIndex(idx, clicks: clicks)
            }
            return .clickLabel(tok)
        }
        if rest.count >= 2, let x = Double(rest[0]), let y = Double(rest[1]) {
            return .clickPoint(x: x, y: y, clicks: clicks, button: button)
        }
        return .clickLabel(rest.joined(separator: " "))
    }

    private static func stripFirstWord(from s: String) -> String {
        guard let spaceIdx = s.firstIndex(where: \.isWhitespace) else { return "" }
        return String(s[spaceIdx...]).trimmingCharacters(in: .whitespaces)
    }

    private static func unquote(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.count >= 2, ((t.hasPrefix("\"") && t.hasSuffix("\"")) || (t.hasPrefix("'") && t.hasSuffix("'"))) {
            return String(t.dropFirst().dropLast())
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\n", with: "\n")
        }
        return t
    }

    private static func tokenize(_ s: String) -> [String] {
        var result: [String] = []
        var current = ""
        var inQuote: Character? = nil
        var escaped = false

        for ch in s {
            if escaped {
                current.append(ch == "n" ? "\n" : ch)
                escaped = false
                continue
            }
            if ch == "\\" && inQuote != nil {
                escaped = true
                continue
            }
            if let q = inQuote {
                if ch == q { inQuote = nil } else { current.append(ch) }
                continue
            }
            if ch == "\"" || ch == "'" {
                inQuote = ch
                continue
            }
            if ch.isWhitespace || ch == "," {
                if !current.isEmpty {
                    result.append(current)
                    current = ""
                }
                continue
            }
            current.append(ch)
        }
        if !current.isEmpty { result.append(current) }
        return result
    }
}

/// Privacy constants shared across AX cache, SafetyGate, and ScreenCaptureKit capture.
enum LylaControlPrivacy {
    /// Password managers & OS credential prompts that are ALWAYS excluded from capture and automation.
    static let excludedPasswordManagerBundleIDs: Set<String> = [
        "com.1password.1password",
        "com.1password.1password7",
        "com.agilebits.onepassword7",
        "com.agilebits.onepassword-osx",
        "com.bitwarden.desktop",
        "com.apple.Passwords",
        "com.apple.keychainaccess",
        "com.apple.loginwindow",
        "com.apple.SecurityAgent",
        "com.dashlane.Dashlane",
        "org.keepassxc.keepassxc",
    ]

    static func isExcludedApp(bundleID: String?, extraExcluded: [String] = []) -> Bool {
        guard let raw = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else {
            return false
        }
        for blocked in excludedPasswordManagerBundleIDs {
            let b = blocked.lowercased()
            if raw == b || raw.hasPrefix(b + ".") { return true }
        }
        for extra in extraExcluded {
            let b = extra.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !b.isEmpty && (raw == b || raw.hasPrefix(b + ".")) { return true }
        }
        return false
    }

    /// Strips credential-bearing environment variables before spawning local helpers (`open`, `shortcuts`, `mdfind`).
    static func sanitizedEnvironment(base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        let blockedTokens = ["KEY", "SECRET", "TOKEN", "PASSWORD", "PASSWD", "CREDENTIAL", "AUTH", "COOKIE"]
        var out: [String: String] = [:]
        for (k, v) in base {
            let upper = k.uppercased()
            if blockedTokens.contains(where: { upper.contains($0) }) { continue }
            out[k] = v
        }
        return out
    }
}
