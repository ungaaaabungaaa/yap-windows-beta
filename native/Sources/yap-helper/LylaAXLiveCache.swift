// Portions adapted from Glide (https://github.com/wrong-nebula/glide),
// Copyright (c) 2026 wrong-nebula, licensed under the MIT License.

import AppKit
import ApplicationServices
import Foundation
import os

/// Push-based macOS Accessibility cache backed by `AXObserver` and `NSWorkspace` activation events.
/// Keeps the active window's interactive elements hot in memory (~0.1 ms lookup vs ~35–50 ms cold walk)
/// and caches each app's flattened `AXMenuBar` titles across requests.
///
/// Privacy & safety invariants:
/// - Never reads or caches password managers or `excludedBundleIDs`.
/// - Never reads values from `AXSecureTextField` or `AXProtectedContent`.
/// - Invalidates immediately on focus, window, or destruction notifications.
final class LylaAXLiveCache: @unchecked Sendable {
    struct CachedTree: Sendable {
        var pid: Int32
        var appName: String
        var bundleID: String?
        var windowTitle: String
        var focusedIsSecure: Bool
        var elements: [LylaControlElement]
        var timestamp: Date
    }

    private struct State {
        var tree: CachedTree?
        var dirty = true
        var observedPid: Int32 = 0
        var menuTitles: [Int32: [String]] = [:]
        var excludedBundleIDs: [String] = []
    }

    static let shared = LylaAXLiveCache()

    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let observerLock = NSLock()
    private var observer: AXObserver?
    private var activationToken: NSObjectProtocol?
    private var debounceWorkItem: DispatchWorkItem?
    let maxAge: TimeInterval

    private static let watchedNotifications: [String] = [
        kAXFocusedUIElementChangedNotification as String,
        kAXFocusedWindowChangedNotification as String,
        kAXMainWindowChangedNotification as String,
        kAXWindowCreatedNotification as String,
        kAXUIElementDestroyedNotification as String,
        kAXTitleChangedNotification as String,
        kAXLayoutChangedNotification as String,
    ]

    private static let debouncedNotifications: Set<String> = [
        kAXTitleChangedNotification as String,
        kAXLayoutChangedNotification as String,
    ]

    init(maxAge: TimeInterval = 1.5) {
        self.maxAge = maxAge
    }

    func updateExcludedBundleIDs(_ bundleIDs: [String]) {
        lock.withLock { $0.excludedBundleIDs = bundleIDs }
    }

    func startObserving() {
        let work = { [weak self] in
            guard let self, self.activationToken == nil else { return }
            self.activationToken = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                self.invalidate()
                let extra = self.lock.withLock { $0.excludedBundleIDs }
                if let app = NSWorkspace.shared.frontmostApplication,
                   app.processIdentifier != getpid(),
                   !LylaControlPrivacy.isExcludedApp(bundleID: app.bundleIdentifier, extraExcluded: extra)
                {
                    self.attachObserver(pid: app.processIdentifier)
                }
            }
            let extra = self.lock.withLock { $0.excludedBundleIDs }
            if let app = NSWorkspace.shared.frontmostApplication,
               app.processIdentifier != getpid(),
               !LylaControlPrivacy.isExcludedApp(bundleID: app.bundleIdentifier, extraExcluded: extra)
            {
                self.attachObserver(pid: app.processIdentifier)
            }
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    func stopObserving() {
        let work = { [weak self] in
            guard let self else { return }
            if let token = self.activationToken {
                NSWorkspace.shared.notificationCenter.removeObserver(token)
                self.activationToken = nil
            }
            self.debounceWorkItem?.cancel()
            self.debounceWorkItem = nil
            self.detachObserver()
            self.invalidate()
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    func invalidate() {
        lock.withLock { st in
            st.dirty = true
            st.tree = nil
        }
    }

    /// Returns a fresh cached AX tree if `pid` matches, no `AXObserver` invalidation fired, and age <= `maxAge`.
    func cachedTree(for pid: Int32, now: Date = Date()) -> CachedTree? {
        lock.withLock { st in
            guard !st.dirty, let tree = st.tree, tree.pid == pid else { return nil }
            guard now.timeIntervalSince(tree.timestamp) <= maxAge else { return nil }
            return tree
        }
    }

    func store(_ tree: CachedTree) {
        let extra = lock.withLock { $0.excludedBundleIDs }
        guard !LylaControlPrivacy.isExcludedApp(bundleID: tree.bundleID, extraExcluded: extra) else {
            invalidate()
            return
        }
        lock.withLock { st in
            st.tree = tree
            st.dirty = false
        }
        let pid = tree.pid
        let needsAttach = lock.withLock { $0.observedPid != pid }
        if needsAttach, pid > 0, pid != getpid() {
            DispatchQueue.main.async { [weak self] in
                self?.attachObserver(pid: pid)
            }
        }
    }

    /// Returns a cached snapshot for the frontmost app or performs a bounded AX walk and caches it.
    /// For excluded password managers / user-excluded apps / Yap's own PID, never reads AX or caches
    /// anything — returns a zero-element metadata-only snapshot so `LylaSafetyGate` always fails closed.
    func snapshotFrontmost(excludedBundleIDs: [String] = []) -> LylaControlSnapshot? {
        guard LylaFocus.unlocked, let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let pid = app.processIdentifier
        guard pid > 0 else { return nil }
        let bounds = Self.mainDisplayBounds()
        let combinedExcluded = excludedBundleIDs.isEmpty
            ? lock.withLock { $0.excludedBundleIDs }
            : excludedBundleIDs
        let isExcluded = LylaControlPrivacy.isExcludedApp(
            bundleID: app.bundleIdentifier,
            extraExcluded: combinedExcluded
        )
        if pid == getpid() || isExcluded {
            return LylaControlSnapshot(
                appName: app.localizedName ?? "Protected App",
                bundleIdentifier: app.bundleIdentifier,
                pid: pid,
                windowTitle: "",
                displayBounds: bounds,
                elements: [],
                focusedIsSecure: isExcluded
            )
        }
        if let cached = cachedTree(for: pid) {
            return LylaControlSnapshot(
                timestamp: cached.timestamp,
                appName: cached.appName,
                bundleIdentifier: cached.bundleID,
                pid: cached.pid,
                windowTitle: cached.windowTitle,
                displayBounds: bounds,
                elements: cached.elements,
                focusedIsSecure: cached.focusedIsSecure
            )
        }

        let read = LylaAXReader.readApplication(
            pid: pid,
            appName: app.localizedName ?? "App",
            bundleID: app.bundleIdentifier
        )
        let tree = CachedTree(
            pid: read.pid,
            appName: read.app,
            bundleID: read.bundleID,
            windowTitle: read.windowTitle,
            focusedIsSecure: read.focusedIsSecure,
            elements: read.elements,
            timestamp: Date()
        )
        store(tree)
        return LylaControlSnapshot(
            timestamp: tree.timestamp,
            appName: tree.appName,
            bundleIdentifier: tree.bundleID,
            pid: tree.pid,
            windowTitle: tree.windowTitle,
            displayBounds: bounds,
            elements: tree.elements,
            focusedIsSecure: tree.focusedIsSecure
        )
    }

    func warmFrontmost(excludedBundleIDs: [String] = []) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            _ = self?.snapshotFrontmost(excludedBundleIDs: excludedBundleIDs)
        }
    }

    func invalidateDebounced(delay: TimeInterval = 0.1) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.debounceWorkItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                self?.invalidate()
            }
            self.debounceWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        }
    }

    func hasCachedMenuTitles(pid: Int32) -> Bool {
        lock.withLock { $0.menuTitles[pid] != nil }
    }

    func cachedMenuMatch(pid: Int32, query: String) -> Bool {
        let q = LylaAXReader.normalizeLabel(query)
        guard !q.isEmpty else { return false }
        guard let titles = lock.withLock({ $0.menuTitles[pid] }) else { return false }
        return titles.contains { $0 == q || $0.hasPrefix(q) || $0.contains(q) }
    }

    func cacheMenuTitles(pid: Int32, titles: [String]) {
        lock.withLock { st in
            if st.menuTitles.count > 24 {
                st.menuTitles.removeAll(keepingCapacity: true)
            }
            st.menuTitles[pid] = titles
        }
    }

    private func attachObserver(pid: Int32) {
        guard AXIsProcessTrusted(), pid > 0, pid != getpid() else { return }
        observerLock.lock()
        defer { observerLock.unlock() }

        let currentPid = lock.withLock { $0.observedPid }
        if currentPid == pid, observer != nil { return }

        if let old = observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(old), .defaultMode)
            observer = nil
        }

        var newObs: AXObserver?
        guard AXObserverCreate(pid, lylaAXObserverCallback, &newObs) == .success, let obs = newObs else { return }
        let appEl = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for notif in Self.watchedNotifications {
            AXObserverAddNotification(obs, appEl, notif as CFString, refcon)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        observer = obs
        lock.withLock { $0.observedPid = pid }
    }

    private func detachObserver() {
        observerLock.lock()
        defer { observerLock.unlock() }
        if let old = observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(old), .defaultMode)
            observer = nil
        }
        lock.withLock { $0.observedPid = 0 }
    }

    fileprivate func handleObserverNotification(_ notification: CFString) {
        let name = notification as String
        if Self.debouncedNotifications.contains(name) {
            invalidateDebounced()
        } else {
            invalidate()
        }
    }

    private static func mainDisplayBounds() -> LylaScreenRect {
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            return LylaScreenRect(x: 0, y: 0, width: screen.frame.width, height: screen.frame.height)
        }
        return LylaScreenRect(x: 0, y: 0, width: 1440, height: 900)
    }
}

private func lylaAXObserverCallback(
    _ observer: AXObserver,
    _ element: AXUIElement,
    _ notification: CFString,
    _ refcon: UnsafeMutableRawPointer?
) {
    guard let refcon else { return }
    let cache = Unmanaged<LylaAXLiveCache>.fromOpaque(refcon).takeUnretainedValue()
    cache.handleObserverNotification(notification)
}

/// Fast macOS Accessibility tree reader and label matcher for Tier-1 control targeting and background `AXPress`.
enum LylaAXReader {
    static let interactiveRoles: Set<String> = [
        "AXButton", "AXTextField", "AXTextArea", "AXSearchField", "AXSecureTextField",
        "AXComboBox", "AXLink", "AXMenuItem", "AXCheckBox", "AXRadioButton",
        "AXPopUpButton", "AXMenuButton", "AXTab", "AXSlider", "AXSwitch", "AXToggle",
        "AXDisclosureTriangle", "AXIncrementor",
    ]

    static let readableRoles: Set<String> = [
        "AXStaticText", "AXHeading", "AXCell", "AXRow", "AXImage",
    ]

    nonisolated(unsafe) private static let pass1Attrs: CFArray = [
        kAXRoleAttribute,
        kAXSubroleAttribute,
        kAXHiddenAttribute,
        "AXProtectedContent",
        kAXChildrenAttribute,
    ] as CFArray

    nonisolated(unsafe) private static let pass2Attrs: CFArray = [
        kAXPositionAttribute,
        kAXSizeAttribute,
        kAXTitleAttribute,
        kAXDescriptionAttribute,
        "AXPlaceholderValue",
        kAXHelpAttribute,
        kAXValueAttribute,
        kAXEnabledAttribute,
    ] as CFArray

    nonisolated(unsafe) private static let menuAttrPair: CFArray = [
        kAXRoleAttribute,
        kAXTitleAttribute,
    ] as CFArray

    static func readApplication(
        pid: Int32,
        appName: String,
        bundleID: String?,
        maxNodes: Int = 180,
        maxDepth: Int = 10,
        includeStaticText: Bool = true
    ) -> (app: String, bundleID: String?, pid: Int32, windowTitle: String, focusedIsSecure: Bool, elements: [LylaControlElement]) {
        guard pid > 0, !LylaControlPrivacy.isExcludedApp(bundleID: bundleID) else {
            return (appName, bundleID, pid, "", false, [])
        }
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.2)

        var windowTitle = ""
        let focusedWin = copyElement(appEl, attr: kAXFocusedWindowAttribute as CFString)
            ?? copyElement(appEl, attr: kAXMainWindowAttribute as CFString)
        if let win = focusedWin {
            windowTitle = copyString(win, attr: kAXTitleAttribute as CFString) ?? ""
        }

        var focusedIsSecure = false
        var focusedElementRef: AXUIElement?
        if let focused = copyElement(appEl, attr: kAXFocusedUIElementAttribute as CFString) {
            focusedElementRef = focused
            focusedIsSecure = isSecure(focused)
        }

        var results: [LylaControlElement] = []
        var visited = 0
        let root = focusedWin ?? appEl
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var head = 0

        while head < queue.count && results.count < maxNodes && visited < 1200 {
            let (node, depth) = queue[head]
            head += 1
            visited += 1
            if depth > maxDepth { continue }

            let p1 = copyMultiple(node, attrs: pass1Attrs)
            let role = (p1[0] as? String) ?? ""
            let subrole = (p1[1] as? String) ?? ""
            if (p1[2] as? Bool) == true { continue } // AXHidden
            let isProtected = (p1[3] as? Bool) == true

            let isSecureNode = isProtected || isSecureRole(role: role, subrole: subrole)
            let isInteractive = interactiveRoles.contains(role)
            let isReadable = includeStaticText && readableRoles.contains(role) && !isSecureNode

            if isInteractive || isReadable {
                let p2 = copyMultiple(node, attrs: pass2Attrs)
                if let frame = extractFrame(posRef: p2[0], sizeRef: p2[1]), frame.width >= 4, frame.height >= 4 {
                    let title = (p2[2] as? String) ?? ""
                    let desc = (p2[3] as? String) ?? ""
                    let placeholder = (p2[4] as? String) ?? ""
                    let help = (p2[5] as? String) ?? ""
                    let rawVal: String?
                    if isSecureNode {
                        rawVal = nil
                    } else if let s = p2[6] as? String {
                        rawVal = s
                    } else if let n = p2[6] as? NSNumber {
                        rawVal = n.stringValue
                    } else {
                        rawVal = nil
                    }

                    let label = [title, desc, placeholder, (role == "AXStaticText" ? (rawVal ?? "") : ""), help]
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .first { !$0.isEmpty } ?? ""

                    if !label.isEmpty || isInteractive {
                        let enabled = (p2[7] as? Bool) ?? true
                        let isFocused = focusedElementRef.map { CFEqual($0, node) } ?? false
                        results.append(LylaControlElement(
                            index: results.count + 1,
                            role: isSecureNode ? "AXSecureTextField" : role,
                            label: label,
                            value: role == "AXStaticText" ? nil : rawVal,
                            frame: frame,
                            source: .accessibility,
                            isEnabled: enabled,
                            isFocused: isFocused,
                            isSecure: isSecureNode
                        ))
                    }
                }
            }

            if depth < maxDepth && !isSecureNode {
                let children = (p1[4] as? [AXUIElement]) ?? []
                for child in children.prefix(80) {
                    queue.append((child, depth + 1))
                }
            }
        }

        return (appName, bundleID, pid, windowTitle, focusedIsSecure, results)
    }

    static func collectMenuTitles(pid: Int32) -> [String] {
        guard pid > 0 else { return [] }
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.2)
        guard let menuBar = copyElement(appEl, attr: kAXMenuBarAttribute as CFString) else { return [] }
        var titles: [String] = []
        collectMenuTitlesRecursive(root: menuBar, depth: 0, into: &titles)
        return titles
    }

    private static func collectMenuTitlesRecursive(root: AXUIElement, depth: Int, into out: inout [String]) {
        guard depth < 4, out.count < 400 else { return }
        for child in menuChildren(of: root) {
            let p1 = copyMultiple(child, attrs: menuAttrPair)
            let role = (p1[0] as? String) ?? ""
            if role == "AXMenuItem", let rawTitle = p1[1] as? String {
                let norm = normalizeLabel(rawTitle)
                if !norm.isEmpty { out.append(norm) }
            }
            collectMenuTitlesRecursive(root: child, depth: depth + 1, into: &out)
        }
    }

    /// Walks an application's `AXMenuBar` without opening visual menus (~5–12 ms).
    static func findMenuItem(pid: Int32, path: [String]) -> AXUIElement? {
        guard pid > 0, !path.isEmpty else { return nil }
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.2)
        guard let menuBar = copyElement(appEl, attr: kAXMenuBarAttribute as CFString) else { return nil }
        let normalized = path.map { normalizeLabel($0) }.filter { !$0.isEmpty }
        guard !normalized.isEmpty else { return nil }

        if normalized.count == 1 {
            return searchMenuRecursive(root: menuBar, query: normalized[0], depth: 0)
        }

        var current = menuBar
        for segment in normalized {
            let candidates = menuChildren(of: current)
            guard let match = candidates.first(where: { el in
                let t = normalizeLabel(copyString(el, attr: kAXTitleAttribute as CFString) ?? "")
                return t == segment || t.hasPrefix(segment) || t.contains(segment)
            }) else { return nil }
            current = match
        }
        return current
    }

    private static func searchMenuRecursive(root: AXUIElement, query: String, depth: Int) -> AXUIElement? {
        guard depth < 4 else { return nil }
        for child in menuChildren(of: root) {
            let title = normalizeLabel(copyString(child, attr: kAXTitleAttribute as CFString) ?? "")
            let role = copyString(child, attr: kAXRoleAttribute as CFString) ?? ""
            if role == "AXMenuItem" && (title == query || title.hasPrefix(query) || title.contains(query)) {
                return child
            }
            if let found = searchMenuRecursive(root: child, query: query, depth: depth + 1) {
                return found
            }
        }
        return nil
    }

    private static func menuChildren(of element: AXUIElement) -> [AXUIElement] {
        var out: [AXUIElement] = []
        for child in copyChildren(element) {
            let role = copyString(child, attr: kAXRoleAttribute as CFString) ?? ""
            if role == "AXMenu" {
                out.append(contentsOf: copyChildren(child))
            } else {
                out.append(child)
            }
        }
        return out
    }

    static func elementAtPoint(pid: Int32, x: Double, y: Double) -> AXUIElement? {
        guard pid > 0 else { return nil }
        let appEl = AXUIElementCreateApplication(pid)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(appEl, Float(x), Float(y), &hit) == .success else { return nil }
        return hit
    }

    /// Re-verifies that the live element at the target's coordinates still belongs to `pid`,
    /// is non-secure, enabled, and matches the expected label/role (guards against stale-target clicks).
    static func verifyLiveTarget(pid: Int32, expected: LylaControlElement) -> Bool {
        guard LylaFocus.unlocked,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let live = elementAtPoint(pid: pid, x: expected.frame.midX, y: expected.frame.midY),
              !isSecure(live)
        else { return false }

        let role = copyString(live, attr: kAXRoleAttribute as CFString) ?? ""
        let title = copyString(live, attr: kAXTitleAttribute as CFString) ?? ""
        let desc = copyString(live, attr: kAXDescriptionAttribute as CFString) ?? ""
        let enabled = copyBool(live, attr: kAXEnabledAttribute as CFString) ?? true
        guard enabled else { return false }

        let expectedLabel = normalizeLabel(expected.label)
        if expectedLabel.isEmpty {
            return role == expected.role
        }
        let liveLabels = [title, desc].map(normalizeLabel).filter { !$0.isEmpty }
        if liveLabels.contains(expectedLabel) { return true }
        // Some buttons wrap an inner AXStaticText child; check parent if role differs.
        if let parent = copyElement(live, attr: kAXParentAttribute as CFString), !isSecure(parent) {
            let pTitle = normalizeLabel(copyString(parent, attr: kAXTitleAttribute as CFString) ?? "")
            let pDesc = normalizeLabel(copyString(parent, attr: kAXDescriptionAttribute as CFString) ?? "")
            if pTitle == expectedLabel || pDesc == expectedLabel { return true }
        }
        return false
    }

    @discardableResult
    static func press(_ element: AXUIElement) -> Bool {
        guard !isSecure(element) else { return false }
        return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
    }

    static func isSecure(_ element: AXUIElement) -> Bool {
        let role = copyString(element, attr: kAXRoleAttribute as CFString) ?? ""
        let subrole = copyString(element, attr: kAXSubroleAttribute as CFString) ?? ""
        let protected = copyBool(element, attr: "AXProtectedContent" as CFString) == true
        return protected || isSecureRole(role: role, subrole: subrole)
    }

    static func isSecureRole(role: String, subrole: String) -> Bool {
        let combined = (role + " " + subrole).lowercased()
        return role == "AXSecureTextField" || subrole == "AXSecureTextField"
            || combined.contains("secure") || combined.contains("password")
    }

    /// Ranked label matching: exact (100) > prefix (75) > word-boundary (60) > substring (40),
    /// with +25 bonus for native interactive AX controls.
    static func matchAll(query: String, in elements: [LylaControlElement]) -> [(element: LylaControlElement, score: Int)] {
        let q = normalizeLabel(query)
        guard !q.isEmpty else { return [] }

        var scored: [(LylaControlElement, Int)] = []
        for el in elements where el.isEnabled {
            let l = normalizeLabel(el.label)
            guard !l.isEmpty else { continue }
            let interactiveBonus = (el.source == .accessibility && interactiveRoles.contains(el.role)) ? 25 : 0
            if l == q {
                scored.append((el, 100 + interactiveBonus))
            } else if l.hasPrefix(q) || q.hasPrefix(l) {
                scored.append((el, 75 + interactiveBonus))
            } else if l.split(separator: " ").contains(Substring(q)) {
                scored.append((el, 60 + interactiveBonus))
            } else if l.contains(q) {
                scored.append((el, 40 + interactiveBonus))
            }
        }
        scored.sort {
            if $0.1 != $1.1 { return $0.1 > $1.1 }
            return $0.0.index < $1.0.index
        }
        return scored
    }

    /// Returns `(best, isUnique)` so ambiguous labels never click the wrong button silently.
    static func match(query: String, in elements: [LylaControlElement]) -> (best: LylaControlElement?, isUnique: Bool) {
        let scored = matchAll(query: query, in: elements)
        guard let top = scored.first else { return (nil, false) }
        let ties = scored.dropFirst().filter {
            $0.score == top.score
                && (abs($0.element.frame.midX - top.element.frame.midX) > 12
                    || abs($0.element.frame.midY - top.element.frame.midY) > 12)
        }
        return (top.element, ties.isEmpty)
    }

    static func normalizeLabel(_ s: String) -> String {
        s.lowercased()
            .replacingOccurrences(of: "…", with: "")
            .replacingOccurrences(of: #"[^\p{L}\p{N}\s]"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Low-level AX Helpers

    static func copyString(_ el: AXUIElement, attr: CFString) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr, &ref) == .success else { return nil }
        return ref as? String
    }

    static func copyBool(_ el: AXUIElement, attr: CFString) -> Bool? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr, &ref) == .success else { return nil }
        return ref as? Bool
    }

    static func copyElement(_ el: AXUIElement, attr: CFString) -> AXUIElement? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr, &ref) == .success, let ref else { return nil }
        return (ref as! AXUIElement)
    }

    static func copyChildren(_ el: AXUIElement) -> [AXUIElement] {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &ref) == .success,
              let arr = ref as? [AXUIElement] else { return [] }
        return arr
    }

    static func copyFrame(_ el: AXUIElement) -> LylaScreenRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sizeRef) == .success else { return nil }
        return extractFrame(posRef: posRef, sizeRef: sizeRef)
    }

    static func copyMultiple(_ el: AXUIElement, attrs: CFArray) -> [CFTypeRef?] {
        let count = CFArrayGetCount(attrs)
        var outRef: CFArray?
        let err = AXUIElementCopyMultipleAttributeValues(el, attrs, AXCopyMultipleAttributeOptions(rawValue: 0), &outRef)
        guard err == .success, let arr = outRef, CFArrayGetCount(arr) == count else {
            return [CFTypeRef?](repeating: nil, count: count)
        }
        var result = [CFTypeRef?](repeating: nil, count: count)
        for i in 0..<count {
            guard let ptr = CFArrayGetValueAtIndex(arr, i) else { continue }
            let val = Unmanaged<AnyObject>.fromOpaque(ptr).takeUnretainedValue()
            if CFGetTypeID(val) == AXValueGetTypeID() {
                let axv = val as! AXValue
                if AXValueGetType(axv) == .axError { continue }
            }
            result[i] = val
        }
        return result
    }

    static func extractFrame(posRef: CFTypeRef?, sizeRef: CFTypeRef?) -> LylaScreenRect? {
        guard let posVal = posRef, let sizeVal = sizeRef,
              CFGetTypeID(posVal) == AXValueGetTypeID(),
              CFGetTypeID(sizeVal) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posVal as! AXValue, .cgPoint, &point),
              AXValueGetValue(sizeVal as! AXValue, .cgSize, &size) else { return nil }
        return LylaScreenRect(x: point.x, y: point.y, width: size.width, height: size.height)
    }
}
