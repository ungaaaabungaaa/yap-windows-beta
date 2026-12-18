// Portions adapted from Glide (https://github.com/wrong-nebula/glide),
// Copyright (c) 2026 wrong-nebula, licensed under the MIT License.

import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// Instant macOS Accessibility window manager (halves, quarters, thirds, center, maximize, next display).
enum LylaWindowManager {
    static func tile(appName: String?, layout: LylaWindowTile) -> (ok: Bool, message: String) {
        guard LylaFocus.unlocked else {
            return (false, "Cannot tile windows while screen is locked or Accessibility is disabled.")
        }
        let app: NSRunningApplication?
        if let name = appName, !name.isEmpty {
            let lower = name.lowercased()
            let compact = lower.replacingOccurrences(of: " ", with: "")
            app = NSWorkspace.shared.runningApplications.first {
                let n = $0.localizedName?.lowercased() ?? ""
                return n == lower || n.replacingOccurrences(of: " ", with: "") == compact || n.contains(lower)
            }
        } else {
            app = NSWorkspace.shared.frontmostApplication
        }

        guard let targetApp = app else {
            return (false, "App '\(appName ?? "frontmost")' not found.")
        }
        guard !LylaControlPrivacy.isExcludedApp(bundleID: targetApp.bundleIdentifier) else {
            return (false, "Refused to manipulate protected app window.")
        }

        let appEl = AXUIElementCreateApplication(targetApp.processIdentifier)
        guard let win = LylaAXReader.copyElement(appEl, attr: kAXFocusedWindowAttribute as CFString)
            ?? LylaAXReader.copyElement(appEl, attr: kAXMainWindowAttribute as CFString)
        else {
            return (false, "No resizable window found for \(targetApp.localizedName ?? "app").")
        }

        let screens = NSScreen.screens
        guard let mainScreen = screens.first else {
            return (false, "No display available.")
        }
        let mainHeight = mainScreen.frame.height
        let currentFrame = LylaAXReader.copyFrame(win) ?? LylaScreenRect(x: 0, y: 0, width: 800, height: 600)

        var targetScreen = screens.first { s in
            let f = toAXFrame(s.frame, mainHeight: mainHeight)
            return f.contains(x: currentFrame.midX, y: currentFrame.midY)
        } ?? mainScreen

        if layout == .nextDisplay, screens.count > 1,
           let idx = screens.firstIndex(where: { $0 == targetScreen })
        {
            targetScreen = screens[(idx + 1) % screens.count]
        }

        let vis = toAXFrame(targetScreen.visibleFrame, mainHeight: mainHeight)
        let dest = computeFrame(visible: vis, layout: layout, current: currentFrame)

        var pos = CGPoint(x: dest.x, y: dest.y)
        var size = CGSize(width: dest.width, height: dest.height)
        guard let posVal = AXValueCreate(.cgPoint, &pos),
              let sizeVal = AXValueCreate(.cgSize, &size)
        else {
            return (false, "Failed to encode AX frame.")
        }

        // Apply size -> position -> size so apps moving between differently sized displays clamp cleanly.
        _ = AXUIElementSetAttributeValue(win, kAXSizeAttribute as CFString, sizeVal)
        let pErr = AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, posVal)
        let sErr = AXUIElementSetAttributeValue(win, kAXSizeAttribute as CFString, sizeVal)

        if pErr == .success || sErr == .success {
            return (true, "Tiled \(targetApp.localizedName ?? "window") to \(layout.rawValue).")
        }
        return (false, "Could not resize \(targetApp.localizedName ?? "window").")
    }

    static func computeFrame(visible v: LylaScreenRect, layout: LylaWindowTile, current: LylaScreenRect) -> LylaScreenRect {
        switch layout {
        case .left:
            return LylaScreenRect(x: v.x, y: v.y, width: v.width / 2, height: v.height)
        case .right:
            return LylaScreenRect(x: v.x + v.width / 2, y: v.y, width: v.width / 2, height: v.height)
        case .top:
            return LylaScreenRect(x: v.x, y: v.y, width: v.width, height: v.height / 2)
        case .bottom:
            return LylaScreenRect(x: v.x, y: v.y + v.height / 2, width: v.width, height: v.height / 2)
        case .topLeft:
            return LylaScreenRect(x: v.x, y: v.y, width: v.width / 2, height: v.height / 2)
        case .topRight:
            return LylaScreenRect(x: v.x + v.width / 2, y: v.y, width: v.width / 2, height: v.height / 2)
        case .bottomLeft:
            return LylaScreenRect(x: v.x, y: v.y + v.height / 2, width: v.width / 2, height: v.height / 2)
        case .bottomRight:
            return LylaScreenRect(x: v.x + v.width / 2, y: v.y + v.height / 2, width: v.width / 2, height: v.height / 2)
        case .leftThird:
            return LylaScreenRect(x: v.x, y: v.y, width: v.width / 3, height: v.height)
        case .centerThird:
            return LylaScreenRect(x: v.x + v.width / 3, y: v.y, width: v.width / 3, height: v.height)
        case .rightThird:
            return LylaScreenRect(x: v.x + v.width * 2 / 3, y: v.y, width: v.width / 3, height: v.height)
        case .leftTwoThirds:
            return LylaScreenRect(x: v.x, y: v.y, width: v.width * 2 / 3, height: v.height)
        case .rightTwoThirds:
            return LylaScreenRect(x: v.x + v.width / 3, y: v.y, width: v.width * 2 / 3, height: v.height)
        case .center:
            let w = min(current.width, v.width * 0.85)
            let h = min(current.height, v.height * 0.85)
            return LylaScreenRect(x: v.x + (v.width - w) / 2, y: v.y + (v.height - h) / 2, width: w, height: h)
        case .maximize:
            return v
        case .almostMaximize:
            let padX = v.width * 0.05
            let padY = v.height * 0.05
            return LylaScreenRect(x: v.x + padX, y: v.y + padY, width: v.width - padX * 2, height: v.height - padY * 2)
        case .nextDisplay:
            let w = min(current.width, v.width)
            let h = min(current.height, v.height)
            return LylaScreenRect(x: v.x + (v.width - w) / 2, y: v.y + (v.height - h) / 2, width: w, height: h)
        }
    }

    private static func toAXFrame(_ r: CGRect, mainHeight: CGFloat) -> LylaScreenRect {
        LylaScreenRect(x: r.origin.x, y: mainHeight - r.origin.y - r.height, width: r.width, height: r.height)
    }
}

/// Tier-2 deterministic macOS bridge: app launch/focus, Spotlight, Apple Shortcuts, and `raycast://` deeplinks.
/// Always runs subprocesses with sanitized environments (`LylaControlPrivacy.sanitizedEnvironment()`).
enum LylaMacOSBridge {
    private static let allowedURLSchemes: Set<String> = [
        "http", "https", "raycast", "x-apple.systempreferences", "mailto", "shortcuts",
    ]

    static func isAllowedURL(_ raw: String) -> Bool {
        var str = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !str.isEmpty, !str.contains(where: \.isWhitespace) else { return false }
        let hasExplicitScheme = str.range(of: #"^[a-zA-Z][a-zA-Z0-9+.-]*:"#, options: .regularExpression) != nil
        if !hasExplicitScheme {
            // Bare hostname only (must contain a dot or be localhost); never wrap other schemes.
            guard str.contains(".") || str.lowercased().hasPrefix("localhost") else { return false }
            str = "https://" + str
        }
        guard let components = URLComponents(string: str),
              let scheme = components.scheme?.lowercased(),
              allowedURLSchemes.contains(scheme)
        else { return false }
        if ["http", "https"].contains(scheme) {
            return components.host?.isEmpty == false && components.user == nil && components.password == nil
        }
        return true
    }

    static func openApp(_ name: String) -> (ok: Bool, message: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("-"), !trimmed.contains("/") else {
            return (false, "Invalid app name '\(trimmed)'.")
        }

        let folderAliases: [String: FileManager.SearchPathDirectory] = [
            "downloads": .downloadsDirectory,
            "desktop": .desktopDirectory,
            "documents": .documentDirectory,
            "applications": .applicationDirectory,
        ]
        if let dir = folderAliases[trimmed.lowercased()],
           let url = FileManager.default.urls(for: dir, in: .userDomainMask).first
        {
            NSWorkspace.shared.open(url)
            return (true, "Opened \(trimmed).")
        }

        let compact = trimmed.lowercased().replacingOccurrences(of: " ", with: "")
        if let running = NSWorkspace.shared.runningApplications.first(where: {
            let n = ($0.localizedName?.lowercased() ?? "")
            return n == trimmed.lowercased() || n.replacingOccurrences(of: " ", with: "") == compact
        }) {
            running.activate(options: [.activateAllWindows])
            return (true, "Focused \(running.localizedName ?? trimmed).")
        }

        let aliases: [String: String] = [
            "textedit": "TextEdit",
            "systemsettings": "System Settings",
            "activitymonitor": "Activity Monitor",
            "appstore": "App Store",
            "voicememos": "Voice Memos",
            "quicktimeplayer": "QuickTime Player",
            "visualstudiocode": "Visual Studio Code",
            "vscode": "Visual Studio Code",
        ]
        let resolved = aliases[compact] ?? trimmed
        let res = runProcess("/usr/bin/open", args: ["-a", resolved])
        if res.exitCode == 0 {
            return (true, "Opened \(resolved).")
        }
        return (false, "Could not open app '\(trimmed)'.")
    }

    static func focusApp(_ name: String) -> (ok: Bool, message: String) {
        let lower = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lower.isEmpty else { return (false, "Empty app name.") }
        if let running = NSWorkspace.shared.runningApplications.first(where: {
            let n = $0.localizedName?.lowercased() ?? ""
            return n == lower || n.contains(lower)
        }) {
            running.activate(options: [.activateAllWindows])
            return (true, "Focused \(running.localizedName ?? name).")
        }
        return openApp(name)
    }

    static func openURL(_ raw: String) -> (ok: Bool, message: String) {
        var str = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasExplicitScheme = str.range(of: #"^[a-zA-Z][a-zA-Z0-9+.-]*:"#, options: .regularExpression) != nil
        if !hasExplicitScheme { str = "https://" + str }
        guard isAllowedURL(raw), let url = URL(string: str) else {
            return (false, "Refused disallowed or invalid URL.")
        }
        let ok = NSWorkspace.shared.open(url)
        return (ok, ok ? "Opened \(str)." : "Failed to open \(str).")
    }

    static func openRaycast(_ raw: String) -> (ok: Bool, message: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let urlStr = trimmed.lowercased().hasPrefix("raycast://") ? trimmed : ("raycast://extensions/" + trimmed)
        guard urlStr.lowercased().hasPrefix("raycast://") else {
            return (false, "Invalid Raycast deeplink.")
        }
        return openURL(urlStr)
    }

    static func runShortcut(name: String, input: String? = nil) -> (ok: Bool, message: String) {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, !cleanName.hasPrefix("-"), !cleanName.contains("/") else {
            return (false, "Invalid shortcut name.")
        }
        var args = ["run", cleanName]
        var tempFile: URL?
        if let input, !input.isEmpty {
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("yap-lyla-sc-\(UUID().uuidString).txt")
            try? input.write(to: tmp, atomically: true, encoding: .utf8)
            args.append(contentsOf: ["--input-path", tmp.path])
            tempFile = tmp
        }
        defer { if let tempFile { try? FileManager.default.removeItem(at: tempFile) } }
        let res = runProcess("/usr/bin/shortcuts", args: args)
        if res.exitCode == 0 {
            let out = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            return (true, out.isEmpty ? "Ran shortcut '\(cleanName)'." : out)
        }
        return (false, "Shortcut '\(cleanName)' failed.")
    }

    static func openSpotlight(query: String) -> (ok: Bool, message: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            let ok = LylaControlExecutor.postChord("cmd+space", pid: nil)
            return (ok, ok ? "Opened Spotlight." : "Could not open Spotlight.")
        }
        // First check if a matching app exists in Spotlight metadata for direct launch.
        let hits = spotlightSearch(query: trimmed, limit: 5)
        if let appPath = hits.first(where: { $0.hasSuffix(".app") }) {
            let ok = NSWorkspace.shared.open(URL(fileURLWithPath: appPath))
            let name = URL(fileURLWithPath: appPath).deletingPathExtension().lastPathComponent
            return (ok, ok ? "Opened \(name) via Spotlight." : "Could not open \(name).")
        }
        let ok = LylaControlExecutor.postChord("cmd+space", pid: nil)
        return (ok, ok ? "Opened Spotlight for '\(trimmed)'." : "Could not open Spotlight.")
    }

    static func spotlightSearch(query: String, limit: Int = 8) -> [String] {
        let safe = query.replacingOccurrences(of: "\"", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !safe.isEmpty, !safe.hasPrefix("-") else { return [] }
        let res = runProcess("/usr/bin/mdfind", args: ["-name", safe], timeout: 3)
        guard res.exitCode == 0 else { return [] }
        return Array(res.stdout.split(separator: "\n").prefix(limit).map(String.init))
    }

    static func runProcess(
        _ launchPath: String,
        args: [String],
        timeout: TimeInterval = 10
    ) -> (exitCode: Int32, stdout: String, stderr: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: launchPath)
        proc.arguments = args
        proc.environment = LylaControlPrivacy.sanitizedEnvironment()

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        do {
            try proc.run()
        } catch {
            return (-1, "", error.localizedDescription)
        }

        let deadline = Date().addingTimeInterval(timeout)
        while proc.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if proc.isRunning {
            proc.terminate()
            return (-2, "", "Timed out after \(Int(timeout))s")
        }

        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        return (
            proc.terminationStatus,
            String(data: outData, encoding: .utf8) ?? "",
            String(data: errData, encoding: .utf8) ?? ""
        )
    }
}

/// Executes approved `LylaControlAction`s via background `AXPress` / `AXMenuItem` when possible,
/// falling back to `CGEvent` with guaranteed modifier cleanup in `defer`.
enum LylaControlExecutor {
    struct ExecutionResult: Sendable, Equatable {
        var ok: Bool
        var message: String
        var usedBackgroundAX: Bool
        var dispatchMs: Double
    }

    static func execute(
        _ action: LylaControlAction,
        mode: LylaControlMode,
        snapshot: LylaControlSnapshot?
    ) -> ExecutionResult {
        let start = CFAbsoluteTimeGetCurrent()
        func finish(_ ok: Bool, _ message: String, backgroundAX: Bool = false) -> ExecutionResult {
            ExecutionResult(
                ok: ok,
                message: message,
                usedBackgroundAX: backgroundAX,
                dispatchMs: (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            )
        }

        guard mode.allowsInputInjection else {
            return finish(true, "Dry-run: \(action.dslLine)", backgroundAX: false)
        }
        guard LylaFocus.unlocked else {
            return finish(false, "Session locked or Accessibility unavailable.")
        }

        let preferBackground = (mode == .background)
        let pid = snapshot?.pid ?? 0

        switch action {
        case .scroll(let direction, let amount):
            let delta = Int32(amount * 3)
            let dy: Int32 = direction == .down ? -delta : (direction == .up ? delta : 0)
            let dx: Int32 = direction == .right ? -delta : (direction == .left ? delta : 0)
            let src = CGEventSource(stateID: .hidSystemState)
            guard let ev = CGEvent(
                scrollWheelEvent2Source: src, units: .line, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0
            ) else {
                return finish(false, "Scroll event creation failed.")
            }
            ev.post(tap: .cghidEventTap)
            return finish(true, "Scrolled \(direction.rawValue).")

        case .press(let chord):
            let targetPid = (preferBackground && pid > 0) ? pid : nil
            let ok = postChord(chord, pid: targetPid)
            return finish(ok, ok ? "Pressed \(chord)." : "Unknown key chord '\(chord)'.", backgroundAX: targetPid != nil)

        case .tile(let app, let layout):
            let r = LylaWindowManager.tile(appName: app, layout: layout)
            return finish(r.ok, r.message, backgroundAX: true)

        case .clickIndex(let idx, let clicks):
            guard let el = snapshot?.element(atIndex: idx) else {
                return finish(false, "Control #\(idx) not found.")
            }
            guard !el.isSecure else {
                return finish(false, "Blocked clicking password/secure field.")
            }
            if clicks == 1 && pid > 0 && (preferBackground || el.source == .accessibility) {
                if let ax = LylaAXReader.elementAtPoint(pid: pid, x: el.frame.midX, y: el.frame.midY),
                   !LylaAXReader.isSecure(ax),
                   LylaAXReader.press(ax)
                {
                    return finish(true, "Pressed \"\(el.label)\".", backgroundAX: true)
                }
            }
            let ok = postClick(x: el.frame.midX, y: el.frame.midY, clicks: clicks, button: "left")
            return finish(ok, ok ? "Clicked \"\(el.label)\"." : "Click failed.")

        case .clickPoint(let x, let y, let clicks, let button):
            if pid > 0, let ax = LylaAXReader.elementAtPoint(pid: pid, x: x, y: y) {
                if LylaAXReader.isSecure(ax) {
                    return finish(false, "Blocked clicking password/secure field.")
                }
                if clicks == 1 && button == "left" && preferBackground && LylaAXReader.press(ax) {
                    return finish(true, "Pressed control in background.", backgroundAX: true)
                }
            }
            let ok = postClick(x: x, y: y, clicks: clicks, button: button)
            return finish(ok, ok ? "Clicked (\(Int(x)), \(Int(y)))." : "Click failed.")

        case .clickLabel(let label):
            if let snap = snapshot {
                let (match, isUnique) = LylaAXReader.match(query: label, in: snap.elements)
                if let match {
                    guard isUnique else {
                        return finish(false, "Multiple controls matched '\(label)'. Say a more specific label.")
                    }
                    return execute(.clickIndex(match.index, clicks: 1), mode: mode, snapshot: snap)
                }
            }
            if pid > 0, let menuEl = LylaAXReader.findMenuItem(pid: pid, path: [label]) {
                let ok = LylaAXReader.press(menuEl)
                return finish(ok, ok ? "Triggered menu '\(label)'." : "Menu '\(label)' failed.", backgroundAX: true)
            }
            return finish(false, "No control matched '\(label)'.")

        case .type(let text):
            if pid > 0 {
                let appEl = AXUIElementCreateApplication(pid)
                if let focused = LylaAXReader.copyElement(appEl, attr: kAXFocusedUIElementAttribute as CFString),
                   LylaAXReader.isSecure(focused)
                {
                    return finish(false, "Blocked typing into password/secure field.")
                }
            }
            let ok = postUnicodeText(text)
            return finish(ok, ok ? "Typed \(text.count) characters." : "Typing failed.")

        case .menu(let path):
            let targetPid = pid > 0 ? pid : (NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0)
            guard targetPid > 0, let item = LylaAXReader.findMenuItem(pid: targetPid, path: path) else {
                return finish(false, "Menu item '\(path.joined(separator: " > "))' not found.")
            }
            let ok = LylaAXReader.press(item)
            return finish(ok, ok ? "Selected menu '\(path.joined(separator: " > "))'." : "Menu failed.", backgroundAX: true)

        case .openApp(let name):
            let r = LylaMacOSBridge.openApp(name)
            return finish(r.ok, r.message, backgroundAX: true)

        case .focusApp(let name):
            let r = LylaMacOSBridge.focusApp(name)
            return finish(r.ok, r.message, backgroundAX: true)

        case .openURL(let url):
            let r = LylaMacOSBridge.openURL(url)
            return finish(r.ok, r.message, backgroundAX: true)

        case .shortcut(let name, let input):
            let r = LylaMacOSBridge.runShortcut(name: name, input: input)
            return finish(r.ok, r.message, backgroundAX: true)

        case .raycast(let deeplink):
            let r = LylaMacOSBridge.openRaycast(deeplink)
            return finish(r.ok, r.message, backgroundAX: true)

        case .spotlight(let query):
            let r = LylaMacOSBridge.openSpotlight(query: query)
            return finish(r.ok, r.message, backgroundAX: true)

        case .stop, .confirmPending, .denyPending:
            return finish(true, action.dslLine, backgroundAX: true)
        }
    }

    // MARK: - CGEvent Helpers

    private static func postClick(x: Double, y: Double, clicks: Int, button: String) -> Bool {
        let pt = CGPoint(x: x, y: y)
        let isRight = button == "right"
        let downType: CGEventType = isRight ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = isRight ? .rightMouseUp : .leftMouseUp
        let btn: CGMouseButton = isRight ? .right : .left
        let src = CGEventSource(stateID: .hidSystemState)
        for n in 1...max(1, clicks) {
            guard let down = CGEvent(mouseEventSource: src, mouseType: downType, mouseCursorPosition: pt, mouseButton: btn),
                  let up = CGEvent(mouseEventSource: src, mouseType: upType, mouseCursorPosition: pt, mouseButton: btn)
            else { return false }
            down.setIntegerValueField(.mouseEventClickState, value: Int64(n))
            up.setIntegerValueField(.mouseEventClickState, value: Int64(n))
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
        return true
    }

    private static func postUnicodeText(_ text: String) -> Bool {
        let src = CGEventSource(stateID: .hidSystemState)
        let units = Array(text.utf16)
        var offset = 0
        while offset < units.count {
            let end = min(offset + 16, units.count)
            var slice = Array(units[offset..<end])
            guard let down = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: false)
            else { return false }
            down.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: &slice)
            up.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: &slice)
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
            offset = end
        }
        return true
    }

    static func postChord(_ chord: String, pid: Int32?) -> Bool {
        guard let parsed = parseChord(chord) else { return false }
        let src = CGEventSource(stateID: .hidSystemState)
        guard let down = CGEvent(keyboardEventSource: src, virtualKey: parsed.keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: src, virtualKey: parsed.keyCode, keyDown: false)
        else { return false }
        down.flags = parsed.flags
        up.flags = parsed.flags

        let clear = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: false)
        clear?.flags = []
        defer {
            if let pid {
                up.postToPid(pid)
                clear?.postToPid(pid)
            } else {
                up.post(tap: .cghidEventTap)
                clear?.post(tap: .cghidEventTap)
            }
        }
        if let pid {
            down.postToPid(pid)
        } else {
            down.post(tap: .cghidEventTap)
        }
        return true
    }

    static func parseChord(_ chord: String) -> (keyCode: CGKeyCode, flags: CGEventFlags)? {
        let parts = chord.lowercased().split(separator: "+").map { String($0).trimmingCharacters(in: .whitespaces) }
        var flags: CGEventFlags = []
        var keyName: String?
        for p in parts {
            switch p {
            case "cmd", "command", "meta", "super": flags.insert(.maskCommand)
            case "ctrl", "control": flags.insert(.maskControl)
            case "opt", "option", "alt": flags.insert(.maskAlternate)
            case "shift": flags.insert(.maskShift)
            case "fn": flags.insert(.maskSecondaryFn)
            default: keyName = p
            }
        }
        guard let keyName, let code = keyCodeMap[keyName] else { return nil }
        return (code, flags)
    }

    private static let keyCodeMap: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19,
        "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28,
        "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "return": 36, "enter": 36,
        "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45,
        "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50, "backspace": 51, "delete": 51,
        "esc": 53, "escape": 53, "f5": 96, "f6": 97, "f7": 98, "f3": 99, "f8": 100,
        "f9": 101, "f11": 103, "f10": 109, "f12": 111, "home": 115, "pageup": 116,
        "forwarddelete": 117, "f4": 118, "end": 119, "f2": 120, "pagedown": 121, "f1": 122,
        "left": 123, "right": 124, "down": 125, "up": 126,
    ]
}
