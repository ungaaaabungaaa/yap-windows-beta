// Portions adapted from Glide (https://github.com/wrong-nebula/glide),
// Copyright (c) 2026 wrong-nebula, licensed under the MIT License.

import Foundation
import os

enum LylaRiskLevel: String, Codable, Sendable, Equatable {
    case low, medium, high, critical
}

enum LylaSafetyDecision: Sendable, Equatable {
    case allow
    case confirm(reason: String, riskLevel: LylaRiskLevel)
    case deny(reason: String)
}

/// Snapshot-bound single-use confirmation ticket. Re-verified before execution so stale UI targets
/// (window switch, button moved, label changed, or expired window) are always rejected.
struct LylaPendingConfirmation: Sendable, Equatable {
    let id: UUID
    let action: LylaControlAction
    let reason: String
    let riskLevel: LylaRiskLevel
    let expectedPID: Int32
    let expectedBundleID: String?
    let expectedWindowTitle: String
    let expectedTarget: LylaControlElement?
    let expectedTileHashes: [UInt64]?
    let displayBounds: LylaScreenRect?
    let createdAt: TimeInterval
    let expiresAt: TimeInterval

    func isExpired(now: TimeInterval) -> Bool {
        now >= expiresAt
    }
}

/// Pure, testable double-Escape emergency-stop detector (`Esc Esc` within `windowSeconds`).
struct LylaEscDoubleTapDetector: Sendable {
    private var lastEscapeTime: TimeInterval?
    let windowSeconds: TimeInterval

    init(windowSeconds: TimeInterval = 0.45) {
        self.windowSeconds = windowSeconds
    }

    mutating func registerEscape(at now: TimeInterval) -> Bool {
        guard let prev = lastEscapeTime, now >= prev, now - prev <= windowSeconds else {
            lastEscapeTime = now
            return false
        }
        lastEscapeTime = nil
        return true
    }

    mutating func reset() {
        lastEscapeTime = nil
    }
}

/// Deterministic local safety policy running strictly outside any LLM.
///
/// Guarantees:
/// - Hard-blocks password/secure fields (`AXSecureTextField`), password-manager apps, self-clicks on Yap windows,
///   and locked/secure-input macOS sessions.
/// - Gates sensitive/destructive UI labels (`send`, `delete`, `pay`, `publish`, ...), destructive shell strings
///   (`rm -rf`, `sudo`, `git push --force`, ...), and risky chords (`Cmd+Q`, `Cmd+Backspace`, ...) behind
///   single-use confirmation with stale-target re-verification.
/// - Supports emergency stop (`Esc Esc` / `"stop"`) that immediately invalidates pending confirmations.
final class LylaSafetyGate: @unchecked Sendable {
    private struct State {
        var selfOverlayFrames: [LylaScreenRect] = []
        var selfPID: Int32 = getpid()
        var excludedBundleIDs: [String] = []
        var consecutiveDenials = 0
        var lastBatchKey: String?
        var repeatedBatchCount = 0
        var pending: LylaPendingConfirmation?
        var emergencyStopped = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let clock: () -> TimeInterval

    static let confirmationTTLSeconds: TimeInterval = 10.0

    static let riskyLabelWords: [String] = [
        "send", "submit", "delete", "remove", "trash", "erase", "wipe", "destroy",
        "pay", "purchase", "buy", "checkout", "confirm order", "transfer",
        "publish", "post", "tweet", "share", "upload", "approve", "merge",
        "sign out", "log out", "quit", "shut down", "restart", "empty trash",
        "unsubscribe", "revoke", "overwrite", "replace", "format",
    ]

    static let destructiveShellPatterns: [String] = [
        #"\brm\s+-[^\s]*r"#,
        #"\bsudo\b"#,
        #"\bmkfs\b"#,
        #"\bdd\s+if="#,
        #"\bcurl\b.*\|\s*(?:sh|bash|zsh)"#,
        #"\bgit\s+push\s+.*--force"#,
        #"\bgit\s+reset\s+--hard"#,
        #"\bdrop\s+(?:table|database)\b"#,
        #"\btruncate\s+table\b"#,
        #"\bchmod\s+777\b"#,
    ]

    static let highRiskChords: Set<String> = [
        "cmd+q", "command+q", "cmd+backspace", "cmd+delete",
        "cmd+shift+backspace", "cmd+shift+delete", "cmd+opt+esc", "cmd+option+esc",
    ]

    static let mediumRiskChords: Set<String> = [
        "cmd+w", "command+w", "cmd+return", "cmd+enter",
    ]

    static let safeAssistChords: Set<String> = [
        "ctrl+tab", "ctrl+shift+tab", "cmd+t", "cmd+shift+t", "cmd+r",
        "cmd+[", "cmd+]", "cmd+=", "cmd+-", "cmd+0", "cmd+c", "cmd+v", "cmd+x",
        "cmd+z", "cmd+shift+z", "cmd+a", "cmd+b", "cmd+i", "cmd+u", "cmd+s",
        "cmd+f", "cmd+m", "cmd+h", "cmd+tab", "cmd+space", "cmd+up", "cmd+down",
    ]

    init(selfPID: Int32 = getpid(), clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.clock = clock
        lock.withLock { $0.selfPID = selfPID }
    }

    func updateOverlayFrames(_ frames: [LylaScreenRect]) {
        lock.withLock { $0.selfOverlayFrames = frames }
    }

    func updateExcludedBundleIDs(_ bundleIDs: [String]) {
        lock.withLock { $0.excludedBundleIDs = bundleIDs }
    }

    var pendingConfirmation: LylaPendingConfirmation? {
        let now = clock()
        return lock.withLock { st in
            if let p = st.pending, p.isExpired(now: now) {
                st.pending = nil
                return nil
            }
            return st.pending
        }
    }

    var isEmergencyStopped: Bool {
        lock.withLock { $0.emergencyStopped }
    }

    /// Emergency stop (`Esc Esc` or `"stop"`): immediately clears any pending confirmation and halts the task.
    func triggerEmergencyStop() {
        lock.withLock { st in
            st.emergencyStopped = true
            st.pending = nil
            st.lastBatchKey = nil
            st.repeatedBatchCount = 0
        }
    }

    func clearEmergencyStop() {
        lock.withLock { $0.emergencyStopped = false }
    }

    func resetTask() {
        lock.withLock { st in
            st.consecutiveDenials = 0
            st.lastBatchKey = nil
            st.repeatedBatchCount = 0
            st.pending = nil
            st.emergencyStopped = false
        }
    }

    @discardableResult
    func recordDenial() -> Bool {
        lock.withLock { st in
            st.pending = nil
            st.consecutiveDenials += 1
            return st.consecutiveDenials >= 3
        }
    }

    func recordApproval() {
        lock.withLock { $0.consecutiveDenials = 0 }
    }

    /// Detects stalling loops (3rd identical batch on an unchanged screen).
    func checkBatchStall(actions: [LylaControlAction], frameHash: UInt64?) -> Bool {
        let key = actions.map(\.dslLine).joined(separator: ";") + "@\(frameHash ?? 0)"
        return lock.withLock { st in
            if key == st.lastBatchKey {
                st.repeatedBatchCount += 1
                return st.repeatedBatchCount >= 2
            }
            st.lastBatchKey = key
            st.repeatedBatchCount = 0
            return false
        }
    }

    /// Evaluates one action deterministically against session state, password-field guards,
    /// self-click guards, sensitive/destructive rules, and the active `LylaControlMode`.
    func evaluate(
        action: LylaControlAction,
        mode: LylaControlMode,
        snapshot: LylaControlSnapshot?,
        sessionUnlocked: Bool = true
    ) -> LylaSafetyDecision {
        // Meta control actions are always evaluated immediately.
        if action.isControlMeta { return .allow }

        // Fail closed when screen is locked, secure input is enabled, or Accessibility is missing.
        guard sessionUnlocked else {
            return .deny(reason: "Blocked while screen is locked, secure input is active, or Accessibility is off.")
        }

        let (overlayFrames, selfPID, extraExcluded) = lock.withLock {
            ($0.selfOverlayFrames, $0.selfPID, $0.excludedBundleIDs)
        }

        // Never automate inside excluded apps or password managers.
        if let bundleID = snapshot?.bundleIdentifier,
           LylaControlPrivacy.isExcludedApp(bundleID: bundleID, extraExcluded: extraExcluded)
        {
            return .deny(reason: "Blocked inside protected app (\(bundleID)).")
        }

        // Never target Yap's own process with synthetic clicks/typing/keys.
        if let snap = snapshot, snap.pid == selfPID {
            switch action {
            case .clickPoint, .clickIndex, .clickLabel, .type, .press, .menu:
                return .deny(reason: "Rejected self-target action on Yap window.")
            default:
                break
            }
        }

        // Hard-block typing into password/secure fields; gate destructive shell strings.
        if case .type(let text) = action {
            if snapshot?.focusedIsSecure == true {
                return .deny(reason: "Blocked typing into a password/secure field (AXSecureTextField).")
            }
            let lower = text.lowercased()
            for pattern in Self.destructiveShellPatterns {
                if lower.range(of: pattern, options: .regularExpression) != nil {
                    return .confirm(reason: "Typed text matches destructive shell pattern.", riskLevel: .critical)
                }
            }
        }

        // Reject self-clicks on Yap overlays & password fields; gate risky UI labels.
        if case .clickPoint(let x, let y, _, _) = action {
            if overlayFrames.contains(where: { $0.contains(x: x, y: y) }) {
                return .deny(reason: "Rejected self-click on Yap overlay.")
            }
            if let hitEl = snapshot?.elements.first(where: { $0.frame.contains(x: x, y: y) }) {
                if hitEl.isSecure {
                    return .deny(reason: "Blocked clicking password/secure field (\(hitEl.label)).")
                }
                if let hit = matchedRiskyWord(hitEl.label) {
                    return .confirm(reason: "Clicking \"\(hitEl.label)\" matches sensitive action '\(hit)'.", riskLevel: .high)
                }
            }
        }

        if case .clickIndex(let idx, _) = action, let el = snapshot?.element(atIndex: idx) {
            if overlayFrames.contains(where: { $0.contains(x: el.frame.midX, y: el.frame.midY) }) {
                return .deny(reason: "Rejected self-click on Yap overlay.")
            }
            if el.isSecure {
                return .deny(reason: "Blocked clicking password/secure field (\(el.label)).")
            }
            if let hit = matchedRiskyWord(el.label) {
                return .confirm(reason: "Clicking \"\(el.label)\" matches sensitive action '\(hit)'.", riskLevel: .high)
            }
        }

        if case .clickLabel(let label) = action {
            if let snap = snapshot {
                let (match, _) = LylaAXReader.match(query: label, in: snap.elements)
                if let el = match {
                    if overlayFrames.contains(where: { $0.contains(x: el.frame.midX, y: el.frame.midY) }) {
                        return .deny(reason: "Rejected self-click on Yap overlay.")
                    }
                    if el.isSecure {
                        return .deny(reason: "Blocked clicking password/secure field (\(el.label)).")
                    }
                    if let hit = matchedRiskyWord(el.label) {
                        return .confirm(reason: "Clicking \"\(el.label)\" matches sensitive action '\(hit)'.", riskLevel: .high)
                    }
                }
            }
            if let hit = matchedRiskyWord(label) {
                return .confirm(reason: "Clicking \"\(label)\" matches sensitive action '\(hit)'.", riskLevel: .high)
            }
        }

        if case .menu(let path) = action, let last = path.last, let hit = matchedRiskyWord(last) {
            return .confirm(reason: "Menu item \"\(path.joined(separator: " > "))\" matches '\(hit)'.", riskLevel: .high)
        }

        if case .shortcut(let name, _) = action, let hit = matchedRiskyWord(name) {
            return .confirm(reason: "Shortcut \"\(name)\" matches sensitive action '\(hit)'.", riskLevel: .high)
        }

        // Risky keyboard shortcuts.
        if case .press(let chord) = action {
            let norm = chord.lowercased().replacingOccurrences(of: " ", with: "")
            if Self.highRiskChords.contains(norm) {
                return .confirm(reason: "Shortcut \(chord) can quit an app or delete data.", riskLevel: .high)
            }
            if Self.mediumRiskChords.contains(norm) && mode != .drive {
                return .confirm(reason: "Shortcut \(chord) closes a window or sends a message.", riskLevel: .medium)
            }
        }

        // Disallow non-allowlisted URL schemes early.
        if case .openURL(let raw) = action {
            if !LylaMacOSBridge.isAllowedURL(raw) {
                return .deny(reason: "Refused disallowed URL scheme: \(raw)")
            }
        }
        if case .raycast(let raw) = action {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if trimmed.contains("://") && !trimmed.hasPrefix("raycast://") {
                return .deny(reason: "Refused non-raycast deeplink scheme.")
            }
        }

        // Guide and dry-run never inject OS input (checked after hard-blocks so security reasons surface first).
        if !mode.allowsInputInjection {
            return .deny(reason: "Mode '\(mode.displayName)' does not allow OS input.")
        }

        // Mode-level gates.
        if mode == .review {
            return .confirm(reason: "Review mode: allow `\(action.dslLine)`?", riskLevel: .low)
        }

        if mode == .assist {
            switch action {
            case .scroll, .tile, .openApp, .focusApp, .openURL, .raycast, .spotlight, .shortcut:
                return .allow
            case .press(let chord):
                let norm = chord.lowercased().replacingOccurrences(of: " ", with: "")
                if Self.safeAssistChords.contains(norm) { return .allow }
                return .confirm(reason: "Assist mode: confirm shortcut `\(chord)`?", riskLevel: .low)
            default:
                return .confirm(reason: "Assist mode: confirm `\(action.dslLine)`?", riskLevel: .low)
            }
        }

        return .allow
    }

    /// Arms a single-use confirmation ticket bound to the current window, target element, and optional frame tiles.
    @discardableResult
    func armConfirmation(
        action: LylaControlAction,
        reason: String,
        riskLevel: LylaRiskLevel,
        snapshot: LylaControlSnapshot?,
        target: LylaControlElement?
    ) -> LylaPendingConfirmation {
        let now = clock()
        let ticket = LylaPendingConfirmation(
            id: UUID(),
            action: action,
            reason: reason,
            riskLevel: riskLevel,
            expectedPID: snapshot?.pid ?? 0,
            expectedBundleID: snapshot?.bundleIdentifier,
            expectedWindowTitle: snapshot?.windowTitle ?? "",
            expectedTarget: target,
            expectedTileHashes: snapshot?.tileHashes,
            displayBounds: snapshot?.displayBounds,
            createdAt: now,
            expiresAt: now + Self.confirmationTTLSeconds
        )
        lock.withLock { $0.pending = ticket }
        return ticket
    }

    /// Consumes and re-verifies the pending confirmation ticket against a fresh snapshot (and optional live AX check).
    /// Returns the approved action only if the ticket is unexpired, single-use, and the target is not stale.
    func consumeVerifiedConfirmation(
        freshSnapshot: LylaControlSnapshot?,
        liveTargetMatches: ((LylaControlElement) -> Bool)? = nil
    ) -> Result<LylaControlAction, LylaStaleTargetError> {
        let now = clock()
        let ticket: LylaPendingConfirmation? = lock.withLock { st in
            let p = st.pending
            st.pending = nil
            return p
        }
        guard let ticket else { return .failure(.noPendingConfirmation) }
        guard !ticket.isExpired(now: now) else { return .failure(.expired) }

        // If the pending action was bound to a specific window/app, verify focus has not drifted.
        if ticket.expectedPID > 0 {
            guard let fresh = freshSnapshot, fresh.pid == ticket.expectedPID else {
                return .failure(.applicationChanged)
            }
            if !ticket.expectedWindowTitle.isEmpty && fresh.windowTitle != ticket.expectedWindowTitle {
                return .failure(.windowChanged)
            }
            if fresh.focusedIsSecure {
                return .failure(.targetBecameSecure)
            }
            if let expected = ticket.expectedTarget {
                // Re-verify the control still exists at roughly the same location with the same label and is non-secure.
                guard let current = fresh.elements.first(where: {
                    LylaAXReader.normalizeLabel($0.label) == LylaAXReader.normalizeLabel(expected.label)
                        && $0.role == expected.role
                        && abs($0.frame.midX - expected.frame.midX) <= 24
                        && abs($0.frame.midY - expected.frame.midY) <= 24
                }) else {
                    return .failure(.targetMovedOrDisappeared)
                }
                guard current.isEnabled, !current.isSecure else {
                    return .failure(.targetBecameSecure)
                }
                if let liveCheck = liveTargetMatches, !liveCheck(expected) {
                    return .failure(.liveTargetMismatch)
                }
                // Optional visual tile hash check (when T3 frame hashes were captured).
                if let beforeTiles = ticket.expectedTileHashes,
                   let afterTiles = fresh.tileHashes,
                   let bounds = ticket.displayBounds,
                   bounds.width > 0, bounds.height > 0
                {
                    let nx = (expected.frame.midX - bounds.x) / bounds.width
                    let ny = (expected.frame.midY - bounds.y) / bounds.height
                    if LylaFrameDiffer.regionChanged(
                        normalizedX: nx, normalizedY: ny, beforeTiles: beforeTiles, afterTiles: afterTiles
                    ) {
                        return .failure(.visualRegionChanged)
                    }
                }
            }
        }

        recordApproval()
        return .success(ticket.action)
    }

    func matchedRiskyWord(_ label: String) -> String? {
        let lower = LylaAXReader.normalizeLabel(label)
        guard !lower.isEmpty else { return nil }
        let padded = " \(lower) "
        for word in Self.riskyLabelWords {
            if padded.contains(" \(word) ") {
                return word
            }
        }
        return nil
    }
}

enum LylaStaleTargetError: Error, Equatable, Sendable {
    case noPendingConfirmation
    case expired
    case applicationChanged
    case windowChanged
    case targetMovedOrDisappeared
    case targetBecameSecure
    case liveTargetMismatch
    case visualRegionChanged

    var message: String {
        switch self {
        case .noPendingConfirmation: return "No pending action to confirm."
        case .expired: return "Confirmation expired. Repeat the command to try again."
        case .applicationChanged: return "Active app changed before confirmation. Cancelled."
        case .windowChanged: return "Window changed before confirmation. Cancelled."
        case .targetMovedOrDisappeared: return "Target control moved or disappeared. Cancelled."
        case .targetBecameSecure: return "Target became disabled or a password field. Blocked."
        case .liveTargetMismatch: return "Live UI target no longer matches. Cancelled."
        case .visualRegionChanged: return "Screen region changed before click. Cancelled."
        }
    }
}
