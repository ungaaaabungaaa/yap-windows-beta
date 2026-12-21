import AppKit
import ApplicationServices
import DiveCore

/// Reads the front window through macOS Accessibility off the main thread.
actor OsmoScreen {
    struct Item: @unchecked Sendable {
        let target: Target
        let element: AXUIElement
    }

    struct Shot: @unchecked Sendable {
        let pid: pid_t
        let app: String
        let bundle: String
        let window: CGRect
        let items: [Item]
        let complete: Bool
        let ms: Double
        var win: Win?

        var targets: [Target] { items.map(\.target) }
        /// False when only the menu bar and the window's own buttons answered.
        var hasPage: Bool { items.contains { $0.target.role != "menu" && $0.target.role != "window button" } }
    }

    /// One window of an app, identified by its AXUIElement.
    struct Win: @unchecked Sendable {
        let element: AXUIElement
        static func == (a: Win, b: Win) -> Bool { CFEqual(a.element, b.element) }
    }

    struct Front: Sendable {
        let pid: pid_t
        let name: String
        let bundle: String
        var window: Win?

        func same(_ other: Front) -> Bool {
            pid == other.pid && (window == nil || other.window == nil || window! == other.window!)
        }

        @MainActor static func current() -> Front? {
            if let app = NSWorkspace.shared.frontmostApplication,
               app.processIdentifier != getpid() {
                return Front(
                    pid: app.processIdentifier,
                    name: app.localizedName ?? "App",
                    bundle: app.bundleIdentifier ?? ""
                )
            }
            if let fallback = behind() ?? NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first {
                return Front(
                    pid: fallback.processIdentifier,
                    name: fallback.localizedName ?? "Finder",
                    bundle: fallback.bundleIdentifier ?? "com.apple.finder"
                )
            }
            return nil
        }

        /// The app whose window is nearest the top, apart from our own process.
        @MainActor static func behind() -> NSRunningApplication? {
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
            return list.lazy
                .filter { $0[kCGWindowLayer as String] as? Int == 0 }
                .compactMap { ($0[kCGWindowOwnerPID as String] as? pid_t).flatMap(NSRunningApplication.init(processIdentifier:)) }
                .first { $0.processIdentifier != getpid() && $0.activationPolicy == .regular }
        }
    }

    enum Hit {
        case clear
        case covered
        case otherApp
    }

    private static let keys = [
        kAXRoleAttribute,
        kAXSubroleAttribute,
        kAXTitleAttribute,
        kAXDescriptionAttribute,
        kAXEnabledAttribute,
        kAXPositionAttribute,
        kAXSizeAttribute,
        kAXChildrenAttribute,
        kAXPlaceholderValueAttribute,
        kAXHelpAttribute,
    ]

    private static let kinds: [String: String] = [
        kAXButtonRole: "button",
        kAXCheckBoxRole: "checkbox",
        kAXRadioButtonRole: "radio",
        "AXLink": "link",
        kAXPopUpButtonRole: "popup",
        kAXMenuButtonRole: "menu",
        kAXMenuItemRole: "menuitem",
        kAXMenuBarItemRole: "menu",
        kAXTextFieldRole: "field",
        kAXTextAreaRole: "textarea",
        kAXComboBoxRole: "field",
        kAXRowRole: "row",
        kAXDisclosureTriangleRole: "disclosure",
    ]

    private let system = AXUIElementCreateSystemWide()

    init() {
        AXUIElementSetMessagingTimeout(system, 0.25)
    }

    static func isBrowser(_ bundle: String) -> Bool {
        bundle.range(
            of: #"^(com\.brave\.Browser|com\.google\.Chrome|org\.chromium|com\.microsoft\.edgemac|com\.vivaldi|com\.operasoftware|company\.thebrowser|ai\.perplexity\.comet)"#,
            options: .regularExpression
        ) != nil
    }

    /// Browsers and Electron apps build their AX tree only when asked.
    func prepare(_ pid: pid_t, _ bundle: String, force: Bool = false) {
        if force || Self.isBrowser(bundle) || bundle == "com.spotify.client" {
            AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            return
        }
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    func focused(_ pid: pid_t) -> Win? {
        element(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute).map(Win.init)
    }

    func exists(_ front: Front) -> Bool {
        front.window.map { copy($0.element, kAXRoleAttribute) != nil } ?? false
    }

    func raise(_ front: Front) {
        if let w = front.window?.element {
            AXUIElementSetAttributeValue(w, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(w, kAXRaiseAction as CFString)
        }
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(front.pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }

    private func window(_ front: Front) -> AXUIElement? {
        if let w = front.window?.element, copy(w, kAXRoleAttribute) != nil { return w }
        return main(of: AXUIElementCreateApplication(front.pid))
    }

    func window(_ pid: pid_t, at place: CGRect) -> Win? {
        let found = (copy(AXUIElementCreateApplication(pid), kAXWindowsAttribute) as? [AXUIElement] ?? []).filter { w in
            guard let r = rect(read(w, [kAXPositionAttribute, kAXSizeAttribute]), 0) else { return false }
            return abs(r.minX - place.minX) < 4
                && abs(r.minY - place.minY) < 4
                && abs(r.width - place.width) < 4
                && abs(r.height - place.height) < 4
        }
        return found.count == 1 ? Win(element: found[0]) : nil
    }

    func place(_ w: Win) -> CGRect? {
        rect(read(w.element, [kAXPositionAttribute, kAXSizeAttribute]), 0)
    }

    func owner(_ point: CGPoint) -> pid_t? {
        var found: AXUIElement?
        var pid: pid_t = 0
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &found) == .success,
              let found,
              AXUIElementGetPid(found, &pid) == .success else {
            return nil
        }
        return pid
    }

    private func main(of app: AXUIElement) -> AXUIElement? {
        element(app, kAXFocusedWindowAttribute)
            ?? element(app, kAXMainWindowAttribute)
            ?? center(app)
    }

    private func center(_ app: AXUIElement) -> AXUIElement? {
        let all = copy(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
        return all.first { copy($0, kAXTitleAttribute) as? String == "Notification Center" } ?? all.first
    }

    func parts(_ pid: pid_t) -> Int {
        guard let window = center(AXUIElementCreateApplication(pid)) else { return 0 }
        var queue = [window]
        var i = 0
        while i < queue.count, i < 400 {
            queue += children(queue[i]).prefix(60)
            i += 1
        }
        return i
    }

    func pressClock() -> Bool {
        let bundles = ["com.apple.controlcenter", "com.apple.systemuiserver", "com.apple.notificationcenterui"]
        for app in NSWorkspace.shared.runningApplications where bundles.contains(app.bundleIdentifier ?? "") {
            guard let bar = element(AXUIElementCreateApplication(app.processIdentifier), "AXExtrasMenuBar") else { continue }
            if let clock = children(bar).first(where: {
                (copy($0, kAXIdentifierAttribute) as? String)?.lowercased().contains("clock") == true
            }) {
                return press(clock)
            }
        }
        return false
    }

    func layout(_ pid: pid_t) -> Int? {
        layout(Front(pid: pid, name: "", bundle: ""))
    }

    func layout(_ front: Front) -> Int? {
        guard let window = window(front) else { return nil }
        let deadline = ContinuousClock.now + .milliseconds(120)
        var queue = [window]
        var i = 0
        var hash = Hasher()
        while i < queue.count, i < 500, .now < deadline {
            let v = read(queue[i], [kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute])
            i += 1
            if let r = rect(v, 0) {
                hash.combine(Int(r.minX))
                hash.combine(Int(r.minY))
            }
            queue += (v[2] as? [AXUIElement] ?? []).prefix(60)
        }
        return i > 3 ? hash.finalize() : nil
    }

    func scan(_ front: Front, budget: Duration = .milliseconds(300)) -> Shot? {
        let began = ContinuousClock.now
        let deadline = began + budget
        let app = AXUIElementCreateApplication(front.pid)
        guard let window = window(front) else { return nil }
        let frame = rect(read(window, [kAXPositionAttribute, kAXSizeAttribute]), 0) ?? .infinite
        var queue: [(AXUIElement, Bool)] = [(window, true)]
        if let bar = element(app, kAXMenuBarAttribute) {
            for item in children(bar).dropFirst() {
                queue.append((item, false))
                if (copy(item, kAXSelectedAttribute) as? Bool) == true {
                    queue += children(item).map { ($0, false) }
                }
            }
        }
        var items: [Item] = []
        var index = 0
        while index < queue.count, index < 3000, items.count < 260, .now < deadline {
            let (node, inWindow) = queue[index]
            index += 1
            let v = read(node, Self.keys)
            guard let role = v[0] as? String else { continue }
            let box = rect(v, 5)
            if inWindow, index > 1, let box, box.width > 0, box.height > 0, !box.intersects(frame),
               role != kAXMenuRole, role != kAXSheetRole {
                continue
            }
            if let kind = Self.kinds[role] ?? ((v[1] as? String)?.hasPrefix("AXNotificationCenter") == true ? "notification" : nil),
               let box, box.width > 2, box.height > 2, (v[4] as? Bool) != false {
                items.append(Item(target: target(node, role: role, kind: kind, values: v, box: box), element: node))
            }
            if role == kAXMenuBarItemRole || role == kAXStaticTextRole || role == kAXTextFieldRole || role == kAXTextAreaRole {
                continue
            }
            if role == kAXTableRole || role == kAXOutlineRole,
               let rows = copy(node, kAXVisibleRowsAttribute) as? [AXUIElement], !rows.isEmpty {
                queue += rows.prefix(200).map { ($0, inWindow) }
            } else if let kids = v[7] as? [AXUIElement] {
                queue += kids.prefix(400).map { ($0, inWindow && role != kAXMenuRole) }
            }
        }
        let took = began.duration(to: .now)
        return Shot(
            pid: front.pid,
            app: front.name,
            bundle: front.bundle,
            window: frame,
            items: items,
            complete: index == queue.count,
            ms: took.osmoMS,
            win: Win(element: window)
        )
    }

    func typing() -> pid_t? {
        guard let app = element(system, kAXFocusedApplicationAttribute) else { return nil }
        var pid: pid_t = 0
        return AXUIElementGetPid(app, &pid) == .success ? pid : nil
    }

    func focus(_ pid: pid_t) -> Target? {
        guard let node = element(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute) else { return nil }
        return current(node)
    }

    func current(_ node: AXUIElement) -> Target? {
        let v = read(node, Self.keys)
        guard let role = v[0] as? String else { return nil }
        let kind = Self.kinds[role]
            ?? ((v[1] as? String)?.hasPrefix("AXNotificationCenter") == true ? "notification" : role)
        return target(node, role: role, kind: kind, values: v, box: rect(v, 5) ?? .zero)
    }

    func hit(_ node: AXUIElement, at point: CGPoint, pid: pid_t) -> Hit {
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &found) == .success,
              var walk = found else {
            return .covered
        }
        var owner: pid_t = 0
        AXUIElementGetPid(walk, &owner)
        if owner == getpid() { return .covered }
        guard owner == pid else { return .otherApp }
        for _ in 0..<12 {
            if CFEqual(walk, node) { return .clear }
            guard let up = element(walk, kAXParentAttribute) else { break }
            walk = up
        }
        return .covered
    }

    func under(_ point: CGPoint, pid: pid_t) -> (item: Item?, text: String)? {
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &found) == .success,
              var walk = found else {
            return nil
        }
        var owner: pid_t = 0
        AXUIElementGetPid(walk, &owner)
        guard owner == pid else { return nil }
        var text = ""
        var item: Item?
        for _ in 0..<6 {
            let v = read(walk, Self.keys)
            guard let role = v[0] as? String, role != kAXWindowRole, role != "AXWebArea" else { break }
            let typed = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role)
            if text.isEmpty, !typed {
                let own = role == kAXStaticTextRole ? copy(walk, kAXValueAttribute) as? String : nil
                text = [own, v[2] as? String, v[3] as? String]
                    .lazy
                    .compactMap { $0?.osmoTrimmed }
                    .first { !$0.isEmpty } ?? ""
            }
            if let kind = Self.kinds[role], let box = rect(v, 5), box.width > 2, box.height > 2 {
                item = Item(target: target(walk, role: role, kind: kind, values: v, box: box), element: walk)
                break
            }
            guard let up = element(walk, kAXParentAttribute) else { break }
            walk = up
        }
        return item == nil && text.isEmpty ? nil : (item, String(text.prefix(300)))
    }

    func title(_ pid: pid_t) -> String {
        element(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute)
            .flatMap { copy($0, kAXTitleAttribute) as? String } ?? ""
    }

    func title(_ front: Front) -> String {
        window(front).flatMap { copy($0, kAXTitleAttribute) as? String } ?? ""
    }

    func oldSearch(_ pid: pid_t) -> Bool {
        guard let node = element(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute),
              copy(node, kAXSubroleAttribute) as? String == kAXSearchFieldSubrole else {
            return false
        }
        return (copy(node, kAXValueAttribute) as? String)?.isEmpty == false
    }

    func fields(_ pid: pid_t) -> [(Target, String)] {
        guard let shot = scan(Front(pid: pid, name: "", bundle: "")) else { return [] }
        return shot.items
            .filter(\.target.isField)
            .map { ($0.target, copy($0.element, kAXValueAttribute) as? String ?? "") }
    }

    func words(_ pid: pid_t) -> [String] {
        words(Front(pid: pid, name: "", bundle: ""))
    }

    func words(_ front: Front) -> [String] {
        let deadline = ContinuousClock.now + .milliseconds(500)
        guard let window = window(front) else { return [] }
        let frame = rect(read(window, [kAXPositionAttribute, kAXSizeAttribute]), 0) ?? .infinite
        var stack = [window]
        var out: [String] = []
        var seen = Set<String>()
        var count = 0
        while let node = stack.popLast(), count < 2500, out.count < 90, .now < deadline {
            count += 1
            let v = read(node, [
                kAXRoleAttribute,
                kAXTitleAttribute,
                kAXDescriptionAttribute,
                kAXPositionAttribute,
                kAXSizeAttribute,
                kAXChildrenAttribute,
            ])
            guard let role = v[0] as? String,
                  ![kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, kAXMenuRole].contains(role) else {
                continue
            }
            if count > 1, let box = rect(v, 3), box.width > 0, box.height > 0, !box.intersects(frame) {
                continue
            }
            let value = role == kAXStaticTextRole || role == kAXValueIndicatorRole
                ? copy(node, kAXValueAttribute) as? String
                : nil
            for s in [value, v[1] as? String, v[2] as? String] {
                if let s = s?.osmoTrimmed, s.count > 1, seen.insert(s).inserted {
                    out.append(s)
                }
            }
            stack += (v[5] as? [AXUIElement] ?? []).prefix(300).reversed()
        }
        return out
    }

    func press(_ node: AXUIElement) -> Bool {
        AXUIElementPerformAction(node, kAXPressAction as CFString) == .success
    }

    // MARK: - Private AX helpers

    private func target(_ node: AXUIElement, role: String, kind: String, values v: [AnyObject?], box: CGRect) -> Target {
        var kind = kind
        switch v[1] as? String {
        case kAXSecureTextFieldSubrole: kind = "password"
        case kAXSearchFieldSubrole: kind = "search"
        case "AXTabButton": kind = "tab"
        case kAXCloseButtonSubrole, kAXMinimizeButtonSubrole, kAXZoomButtonSubrole, "AXFullScreenButton": kind = "window button"
        default: break
        }
        let order = kind == "field" || kind == "textarea" || kind == "search" ? [2, 3, 8, 9] : [2, 3, 9]
        var label = order.lazy.compactMap { (v[$0] as? String)?.osmoTrimmed }.first { !$0.isEmpty } ?? ""
        // Never read what is written inside a text field.
        if label.isEmpty, !["field", "textarea", "search", "password"].contains(kind) {
            var left = 8
            label = text(inside: v[7] as? [AXUIElement] ?? [], left: &left)
        }
        let checked = kind == "checkbox" || kind == "radio"
            ? (copy(node, kAXValueAttribute) as? NSNumber).map { $0 != 0 }
            : nil
        return Target(role: kind, label: String(label.prefix(120)), checked: checked, rect: box)
    }

    private func text(inside nodes: [AXUIElement], left: inout Int) -> String {
        for node in nodes where left > 0 {
            left -= 1
            let v = read(node, [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXChildrenAttribute])
            let own = v[0] as? String == kAXStaticTextRole ? copy(node, kAXValueAttribute) as? String : nil
            for s in [own, v[1] as? String, v[2] as? String] {
                if let s = s?.osmoTrimmed, !s.isEmpty { return s }
            }
            let deeper = text(inside: v[3] as? [AXUIElement] ?? [], left: &left)
            if !deeper.isEmpty { return deeper }
        }
        return ""
    }

    private func read(_ node: AXUIElement, _ keys: [String]) -> [AnyObject?] {
        var out: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(node, keys as CFArray, [], &out) == .success,
              let values = out as? [AnyObject],
              values.count == keys.count else {
            return Array(repeating: nil, count: keys.count)
        }
        return values
    }

    private func copy(_ node: AXUIElement, _ key: String) -> AnyObject? {
        var out: CFTypeRef?
        return AXUIElementCopyAttributeValue(node, key as CFString, &out) == .success ? out : nil
    }

    private func element(_ node: AXUIElement, _ key: String) -> AXUIElement? {
        guard let v = copy(node, key), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    private func children(_ node: AXUIElement) -> [AXUIElement] {
        copy(node, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private func rect(_ v: [AnyObject?], _ i: Int) -> CGRect? {
        guard let a = v[i], let b = v[i + 1],
              CFGetTypeID(a) == AXValueGetTypeID(),
              CFGetTypeID(b) == AXValueGetTypeID() else {
            return nil
        }
        var p = CGPoint.zero
        var s = CGSize.zero
        guard AXValueGetValue(a as! AXValue, .cgPoint, &p),
              AXValueGetValue(b as! AXValue, .cgSize, &s) else {
            return nil
        }
        return CGRect(origin: p, size: s)
    }
}
