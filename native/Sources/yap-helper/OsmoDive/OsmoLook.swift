import AppKit
import CoreGraphics
import DiveCore
import ScreenCaptureKit

/// Takes single screenshots only when enabled and requested by a plan.
/// Nothing is recorded and no screenshot is written to disk.
enum OsmoLook {
    static var allowed: Bool { CGPreflightScreenCaptureAccess() }

    /// Password managers whose content never goes into a screenshot.
    static func secret(_ bundle: String) -> Bool {
        bundle.range(
            of: #"(?i)(1password|agilebits|bitwarden|keychain|com\.apple\.passwords|dashlane|lastpass|keepass|enpass|nordpass|proton\.pass|strongbox)"#,
            options: .regularExpression
        ) != nil
    }

    /// Own/overlay apps excluded from whole-screen captures.
    static func excludedFromScreen(_ bundle: String) -> Bool {
        bundle.range(
            of: #"(?i)(yap-dictate|yap-helper|osmodive)"#,
            options: .regularExpression
        ) != nil
    }

    /// Open windows front-to-back. Owners and bounds only (no window titles).
    @MainActor static func windows() -> [Place] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return Array(list.lazy.compactMap { w -> Place? in
            guard w[kCGWindowLayer as String] as? Int == 0,
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  pid != getpid(),
                  let bounds = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds),
                  rect.width >= 100, rect.height >= 60,
                  let app = NSRunningApplication(processIdentifier: pid),
                  app.activationPolicy == .regular else {
                return nil
            }
            return Place(
                app: app.localizedName ?? "App",
                rect: rect,
                pid: pid,
                id: w[kCGWindowNumber as String] as? Int ?? 0
            )
        }.prefix(14))
    }

    @MainActor static func screens() -> [CGRect] {
        NSScreen.screens.compactMap {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID).map(CGDisplayBounds)
        }
    }

    /// One picture of a window with its app's open menus, or of the whole screen that window is on.
    static func take(_ pid: pid_t, _ window: CGRect, whole: Bool) async throws -> Glimpse {
        guard allowed else {
            throw OsmoMiss("macOS does not allow screenshots yet. Enable Yap under Screen & System Audio Recording in System Settings, then reopen it.")
        }
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw OsmoMiss("macOS did not provide a screenshot.")
        }
        let known = !window.isInfinite && !window.isEmpty
        let shared = { (d: SCDisplay) -> CGFloat in
            let r = d.frame.intersection(window)
            return r.isNull ? 0 : r.width * r.height
        }
        guard let display = known
            ? content.displays.max(by: { shared($0) < shared($1) })
            : content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first else {
            throw OsmoMiss("There is no screen to look at.")
        }
        var area = display.frame
        guard #available(macOS 14, *) else {
            throw OsmoMiss("Looking at pictures needs macOS 14 or later. Accessibility controls still work.")
        }
        let filter: SCContentFilter
        if whole {
            let excludedApps = content.applications.filter {
                $0.processID == getpid()
                    || secret($0.bundleIdentifier)
                    || excludedFromScreen($0.bundleIdentifier)
            }
            filter = SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: [])
        } else {
            let own = content.windows.filter { $0.owningApplication?.processID == pid }
            guard let app = own.first?.owningApplication else {
                throw OsmoMiss("There is no window to look at.")
            }
            if secret(app.bundleIdentifier) {
                throw OsmoMiss("I never take pictures of password apps.")
            }
            if excludedFromScreen(app.bundleIdentifier) || app.processID == getpid() {
                throw OsmoMiss("I do not take pictures of Yap or OsmoDive.")
            }
            if known {
                area = own
                    .filter { $0.windowLayer == Int(CGWindowLevelForKey(.popUpMenuWindow)) }
                    .reduce(window) { $0.union($1.frame) }
                    .intersection(display.frame)
            }
            filter = SCContentFilter(display: display, including: own)
        }
        guard !area.isNull, area.width > 8, area.height > 8 else {
            throw OsmoMiss("That window is not on a screen.")
        }
        let setup = SCStreamConfiguration()
        let (width, height) = Glimpse.size(area)
        setup.width = width
        setup.height = height
        setup.showsCursor = false
        setup.sourceRect = area.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        guard let image = try? await captureImage14(filter: filter, setup: setup),
              let jpeg = NSBitmapImageRep(cgImage: image).representation(
                  using: .jpeg,
                  properties: [.compressionFactor: Glimpse.quality]
              ) else {
            throw OsmoMiss("macOS did not provide a screenshot.")
        }
        try Task.checkCancellation()
        return Glimpse(jpeg: jpeg, width: image.width, height: image.height, area: area, whole: whole)
    }

    @available(macOS 14, *)
    private static func captureImage14(filter: SCContentFilter, setup: SCStreamConfiguration) async throws -> CGImage {
        try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: setup)
    }
}
