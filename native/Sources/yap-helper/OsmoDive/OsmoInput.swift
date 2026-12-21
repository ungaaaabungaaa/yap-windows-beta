import AppKit
import CoreGraphics
import DiveCore

/// Creates synthetic mouse and keyboard events for OsmoDive actions.
enum OsmoInput {
    /// Marks our own events so hardware stop-monitors ignore them.
    static let tag = Int64.random(in: 1...Int64.max)

    static func isOurs(_ e: NSEvent) -> Bool {
        e.cgEvent?.getIntegerValueField(.eventSourceUserData) == tag
    }

    static var pointer: CGPoint {
        CGEvent(source: nil)?.location ?? .zero
    }

    private static func post(_ events: CGEvent?..., to pid: pid_t? = nil) throws {
        let ready = events.compactMap { $0 }
        guard ready.count == events.count else {
            throw OsmoDiveError("macOS refused the input event.")
        }
        for e in ready {
            e.setIntegerValueField(.eventSourceUserData, value: tag)
            if let pid {
                e.postToPid(pid)
            } else {
                e.post(tap: .cghidEventTap)
            }
        }
    }

    static func click(_ p: CGPoint, count: Int = 1, right: Bool = false) throws {
        let button: CGMouseButton = right ? .right : .left
        for n in 1...count {
            let down = CGEvent(
                mouseEventSource: nil,
                mouseType: right ? .rightMouseDown : .leftMouseDown,
                mouseCursorPosition: p,
                mouseButton: button
            )
            let up = CGEvent(
                mouseEventSource: nil,
                mouseType: right ? .rightMouseUp : .leftMouseUp,
                mouseCursorPosition: p,
                mouseButton: button
            )
            for e in [down, up] {
                e?.flags = []
                e?.setIntegerValueField(.mouseEventClickState, value: Int64(n))
            }
            try post(down, up)
        }
    }

    static func key(_ keys: [String]) throws {
        guard let last = keys.last, let code = Keys.codes[last] else {
            throw OsmoDiveError("Unknown key.")
        }
        let map: [String: CGEventFlags] = [
            "cmd": .maskCommand,
            "ctrl": .maskControl,
            "option": .maskAlternate,
            "shift": .maskShift,
            "fn": .maskSecondaryFn,
        ]
        let flags = keys.dropLast().reduce(into: CGEventFlags()) { $0.formUnion(map[$1] ?? []) }
        let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)
        let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)
        down?.flags = flags
        up?.flags = flags
        try post(down, up)
    }

    /// Small batches keep typing fast and allow cancellation/stop checks between chunks.
    static func type(_ text: String, to pid: pid_t? = nil, stillOK: () throws -> Void) async throws {
        var group: [UInt16] = []
        func flush() throws {
            guard !group.isEmpty else { return }
            let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)
            let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false)
            for e in [down, up] {
                e?.flags = []
                e?.keyboardSetUnicodeString(stringLength: group.count, unicodeString: group)
            }
            try post(down, up, to: pid)
            group = []
        }
        for c in text {
            let units = Array(String(c).utf16)
            if group.count + units.count > 16 {
                try stillOK()
                try flush()
                try await osmoSleepMS(4)
            }
            group += units
        }
        try stillOK()
        try flush()
    }

    /// Smooth pixel nudge for slow reading scroll.
    static func nudge(_ pixels: Int) throws {
        try post(
            CGEvent(
                scrollWheelEvent2Source: nil,
                units: .pixel,
                wheelCount: 1,
                wheel1: Int32(-pixels),
                wheel2: 0,
                wheel3: 0
            )
        )
    }

    static func aim(_ window: CGRect) throws {
        if !window.isInfinite, !window.contains(pointer) {
            try post(
                CGEvent(
                    mouseEventSource: nil,
                    mouseType: .mouseMoved,
                    mouseCursorPosition: CGPoint(x: window.midX, y: window.midY),
                    mouseButton: .left
                )
            )
        }
    }

    static func scroll(_ lines: Int, in window: CGRect) async throws {
        try aim(window)
        var left = lines
        while left != 0 {
            try Task.checkCancellation()
            let part = max(-6, min(6, left))
            try post(
                CGEvent(
                    scrollWheelEvent2Source: nil,
                    units: .line,
                    wheelCount: 1,
                    wheel1: Int32(-part),
                    wheel2: 0,
                    wheel3: 0
                )
            )
            left -= part
            if left != 0 {
                try await osmoSleepMS(8)
            }
        }
    }
}

/// Finds an installed app or home folder by spoken name.
@MainActor final class OsmoApps {
    private var index: [String: URL] = [:]
    private(set) var names: [String] = []
    private let alias: [String: String] = [
        "settings": "system settings",
        "files": "finder",
        "chrome": "google chrome",
        "code": "visual studio code",
        "vs code": "visual studio code",
        "brave": "brave browser",
        "edge": "microsoft edge",
        "word": "microsoft word",
        "excel": "microsoft excel",
    ]

    init() {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let roots = [
            "/System/Applications",
            "/System/Applications/Utilities",
            "/Applications",
            "/Applications/Utilities",
            home.path + "/Applications",
        ]
        for root in roots {
            for name in (try? fm.contentsOfDirectory(atPath: root)) ?? [] where name.hasSuffix(".app") {
                let url = URL(fileURLWithPath: root).appendingPathComponent(name)
                var shown = fm.displayName(atPath: url.path)
                if shown.hasSuffix(".app") { shown.removeLast(4) }
                index[String(name.dropLast(4)).osmoSearchKey] = url
                index[shown.osmoSearchKey] = url
                names.append(shown)
            }
        }
        index["finder"] = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
        index["safari"] = index["safari"] ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari")
        for folder in ["Desktop", "Downloads", "Documents", "Pictures", "Movies"] {
            index[folder.lowercased()] = home.appendingPathComponent(folder)
        }
        if let browser = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!) {
            index["browser"] = browser
        }
    }

    func grows(_ spoken: String) -> Bool {
        let key = spoken.osmoSearchKey
        return index.keys.contains { $0.hasPrefix(key + " ") }
    }

    func find(_ spoken: String) -> (url: URL, exact: Bool)? {
        let key = spoken.osmoSearchKey.replacingOccurrences(of: " folder", with: "")
        if let url = index[alias[key] ?? key] { return (url, true) }
        let close = Set(index.filter { $0.key.hasPrefix(key + " ") }.values)
        return close.count == 1 ? close.first.map { ($0, false) } : nil
    }

    func opener(_ page: URL, in browser: String?) -> URL? {
        browser.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            ?? NSWorkspace.shared.urlForApplication(toOpen: page)
    }

    func open(_ page: URL, with app: URL, fresh: Bool = false) async throws {
        let ws = NSWorkspace.shared
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        if fresh, let bundle = Bundle(url: app)?.bundleIdentifier {
            config.createsNewApplicationInstance = true
            config.arguments = ["--new-window", page.absoluteString]
            _ = try await ws.openApplication(at: app, configuration: config)
            for _ in 0..<100 where ws.frontmostApplication?.bundleIdentifier != bundle {
                try await osmoSleepMS(20)
            }
            return
        }
        let running = try await ws.open([page], withApplicationAt: app, configuration: config)
        for _ in 0..<100 where !running.isActive {
            try await osmoSleepMS(20)
        }
    }

    func open(_ url: URL) async throws {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        if url.pathExtension == "app" {
            let app = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
            for _ in 0..<150 where !app.isActive {
                try await osmoSleepMS(20)
            }
        } else {
            NSWorkspace.shared.open(url)
            try await osmoSleepMS(250)
        }
    }
}
