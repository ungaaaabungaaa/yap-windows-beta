// Portions adapted from Glide (https://github.com/wrong-nebula/glide),
// Copyright (c) 2026 wrong-nebula, licensed under the MIT License.

import AppKit
import Carbon.HIToolbox
import Foundation

struct LylaControlStepResult: Sendable, Equatable {
    var tier: LylaControlTier
    var action: LylaControlAction
    var ok: Bool
    var message: String
    var requiresConfirmation: Bool
    var confirmationReason: String?
    var riskLevel: LylaRiskLevel?
    var usedBackgroundAX: Bool
    var latencyMs: Double
}

/// Unified T0–T2 + SafetyGate computer-control engine for LYLA (opt-in, 100% local-first).
///
/// Escalation order:
/// - T0 (`<5 ms`, 0 tokens): `LylaControlRouter` (scroll, chords, tiling, repeats, shortcuts, raycast, click/menu syntax).
/// - T1 (`~5–16 ms`, 0 tokens): `LylaAXLiveCache` control & menu-bar lookup + background `AXPress`.
/// - T2 (0 tokens): `LylaMacOSBridge` & `LylaWindowManager`.
/// - Every OS input passes `LylaSafetyGate` (strictly outside any LLM) with single-use stale-target re-verification.
/// - `Esc Esc` or spoken `"stop"` immediately aborts and clears any pending confirmation.
final class LylaControlEngine: @unchecked Sendable {
    let router: LylaControlRouter
    let axCache: LylaAXLiveCache
    let safetyGate: LylaSafetyGate

    private let modeProvider: () -> LylaControlMode
    private let sessionUnlockedProvider: () -> Bool
    private let snapshotProvider: () -> LylaControlSnapshot?
    private let liveTargetVerifier: (Int32, LylaControlElement) -> Bool
    private let executor: (LylaControlAction, LylaControlMode, LylaControlSnapshot?) -> LylaControlExecutor.ExecutionResult
    private let notify: (String) -> Void

    private var escDetector = LylaEscDoubleTapDetector()
    private var escGlobalMonitor: Any?
    private var escLocalMonitor: Any?

    init(
        router: LylaControlRouter = LylaControlRouter(),
        axCache: LylaAXLiveCache = .shared,
        safetyGate: LylaSafetyGate = LylaSafetyGate(),
        mode: @escaping () -> LylaControlMode = { .assist },
        sessionUnlocked: @escaping () -> Bool = { LylaFocus.unlocked },
        snapshotProvider: (() -> LylaControlSnapshot?)? = nil,
        liveTargetVerifier: @escaping (Int32, LylaControlElement) -> Bool = { pid, el in
            LylaAXReader.verifyLiveTarget(pid: pid, expected: el)
        },
        executor: @escaping (LylaControlAction, LylaControlMode, LylaControlSnapshot?) -> LylaControlExecutor.ExecutionResult = {
            LylaControlExecutor.execute($0, mode: $1, snapshot: $2)
        },
        notify: @escaping (String) -> Void = { _ in }
    ) {
        self.router = router
        self.axCache = axCache
        self.safetyGate = safetyGate
        self.modeProvider = mode
        self.sessionUnlockedProvider = sessionUnlocked
        self.snapshotProvider = snapshotProvider ?? { axCache.snapshotFrontmost() }
        self.liveTargetVerifier = liveTargetVerifier
        self.executor = executor
        self.notify = notify
    }

    var hasPendingConfirmation: Bool {
        safetyGate.pendingConfirmation != nil
    }

    func start() {
        axCache.startObserving()
        if Thread.isMainThread {
            installEscapeEmergencyStopMonitor()
        } else {
            DispatchQueue.main.async { [weak self] in self?.installEscapeEmergencyStopMonitor() }
        }
    }

    func stop() {
        if Thread.isMainThread {
            removeEscapeEmergencyStopMonitor()
        } else {
            DispatchQueue.main.async { [weak self] in self?.removeEscapeEmergencyStopMonitor() }
        }
        axCache.stopObserving()
        safetyGate.resetTask()
        router.reset()
    }

    func emergencyStop(reason: String = "Emergency stop") {
        safetyGate.triggerEmergencyStop()
        notify(reason)
    }

    /// Processes a recognized utterance through T0–T2 + SafetyGate.
    /// Returns `nil` when the utterance is not a computer-control command (so Yap can ignore or handle elsewhere).
    func handleUtterance(_ transcript: String) -> [LylaControlStepResult]? {
        guard let actions = router.route(transcript), !actions.isEmpty else { return nil }
        // Do not hijack casual confirmation/denial words ("go ahead", "approve") when nothing is pending.
        if actions.count == 1,
           (actions[0] == .confirmPending || actions[0] == .denyPending),
           !hasPendingConfirmation
        {
            return nil
        }
        return executeRouted(actions)
    }

    func executeRouted(_ actions: [LylaControlAction]) -> [LylaControlStepResult] {
        let mode = modeProvider()
        var results: [LylaControlStepResult] = []

        for action in actions {
            let stepStart = CFAbsoluteTimeGetCurrent()

            // Handle meta-controls first (stop, confirm, deny).
            switch action {
            case .stop:
                emergencyStop(reason: "LYLA stopped")
                results.append(LylaControlStepResult(
                    tier: .localRouter, action: .stop, ok: true, message: "Stopped.",
                    requiresConfirmation: false, confirmationReason: nil, riskLevel: nil,
                    usedBackgroundAX: true, latencyMs: elapsedMs(since: stepStart)
                ))
                return results

            case .denyPending:
                let halted = safetyGate.recordDenial()
                let msg = halted ? "Denied (automation paused after 3 denials)." : "Action cancelled."
                notify(msg)
                results.append(LylaControlStepResult(
                    tier: .localRouter, action: .denyPending, ok: true, message: msg,
                    requiresConfirmation: false, confirmationReason: nil, riskLevel: nil,
                    usedBackgroundAX: true, latencyMs: elapsedMs(since: stepStart)
                ))
                return results

            case .confirmPending:
                let fresh = snapshotProvider()
                let verified = safetyGate.consumeVerifiedConfirmation(
                    freshSnapshot: fresh,
                    liveTargetMatches: { [liveTargetVerifier] expected in
                        guard let pid = fresh?.pid, pid > 0 else { return false }
                        return liveTargetVerifier(pid, expected)
                    }
                )
                switch verified {
                case .failure(let err):
                    notify(err.message)
                    results.append(LylaControlStepResult(
                        tier: .accessibility, action: .confirmPending, ok: false, message: err.message,
                        requiresConfirmation: false, confirmationReason: nil, riskLevel: .high,
                        usedBackgroundAX: false, latencyMs: elapsedMs(since: stepStart)
                    ))
                    return results
                case .success(let approvedAction):
                    let exec = executor(approvedAction, mode, fresh)
                    notify(exec.message)
                    results.append(LylaControlStepResult(
                        tier: approvedAction.baseTier, action: approvedAction, ok: exec.ok, message: exec.message,
                        requiresConfirmation: false, confirmationReason: nil, riskLevel: nil,
                        usedBackgroundAX: exec.usedBackgroundAX, latencyMs: elapsedMs(since: stepStart)
                    ))
                    continue
                }

            default:
                break
            }

            // A fresh explicit command clears a prior emergency-stop latch once the user speaks again.
            if safetyGate.isEmergencyStopped {
                safetyGate.clearEmergencyStop()
            }

            let snapshot = snapshotProvider()

            // Resolve clickLabel via T1 AXLiveCache so SafetyGate inspects the real element & frame.
            var resolvedAction = action
            var resolvedTarget: LylaControlElement?
            var tier = action.baseTier

            if case .clickIndex(let idx, _) = action {
                resolvedTarget = snapshot?.element(atIndex: idx)
            } else if case .clickLabel(let label) = action, let snap = snapshot {
                let (best, isUnique) = LylaAXReader.match(query: label, in: snap.elements)
                if let best, isUnique {
                    resolvedTarget = best
                    resolvedAction = .clickIndex(best.index, clicks: 1)
                    tier = .accessibility
                } else if best != nil && !isUnique {
                    let msg = "Ambiguous target '\(label)'. Say a more specific label."
                    notify(msg)
                    results.append(LylaControlStepResult(
                        tier: .accessibility, action: action, ok: false, message: msg,
                        requiresConfirmation: false, confirmationReason: nil, riskLevel: nil,
                        usedBackgroundAX: false, latencyMs: elapsedMs(since: stepStart)
                    ))
                    return results
                } else if snap.pid > 0 {
                    // Check AXMenuBar cache before failing.
                    if !axCache.hasCachedMenuTitles(pid: snap.pid) {
                        axCache.cacheMenuTitles(pid: snap.pid, titles: LylaAXReader.collectMenuTitles(pid: snap.pid))
                    }
                    if axCache.cachedMenuMatch(pid: snap.pid, query: label) {
                        resolvedAction = .menu([label])
                        tier = .accessibility
                    }
                }
            }

            // Dry-run mode simulates routing and SafetyGate decisions without injecting any OS input
            // or arming executable confirmation tickets.
            if mode == .dryRun {
                let simulated = safetyGate.evaluate(
                    action: resolvedAction,
                    mode: .assist,
                    snapshot: snapshot,
                    sessionUnlocked: sessionUnlockedProvider()
                )
                switch simulated {
                case .deny(let reason):
                    let msg = "Dry run (blocked): \(reason)"
                    notify(msg)
                    results.append(LylaControlStepResult(
                        tier: tier, action: resolvedAction, ok: false, message: msg,
                        requiresConfirmation: false, confirmationReason: reason, riskLevel: .critical,
                        usedBackgroundAX: false, latencyMs: elapsedMs(since: stepStart)
                    ))
                    return results
                case .confirm(let reason, let risk):
                    let msg = "Dry run (would confirm): \(reason)"
                    notify(msg)
                    results.append(LylaControlStepResult(
                        tier: tier, action: resolvedAction, ok: true, message: msg,
                        requiresConfirmation: true, confirmationReason: reason, riskLevel: risk,
                        usedBackgroundAX: false, latencyMs: elapsedMs(since: stepStart)
                    ))
                    return results
                case .allow:
                    let msg = "Dry run (would allow): \(resolvedAction.dslLine)"
                    notify(msg)
                    results.append(LylaControlStepResult(
                        tier: tier, action: resolvedAction, ok: true, message: msg,
                        requiresConfirmation: false, confirmationReason: nil, riskLevel: nil,
                        usedBackgroundAX: false, latencyMs: elapsedMs(since: stepStart)
                    ))
                    continue
                }
            }

            let decision = safetyGate.evaluate(
                action: resolvedAction,
                mode: mode,
                snapshot: snapshot,
                sessionUnlocked: sessionUnlockedProvider()
            )

            switch decision {
            case .deny(let reason):
                notify(reason)
                results.append(LylaControlStepResult(
                    tier: tier, action: resolvedAction, ok: false, message: reason,
                    requiresConfirmation: false, confirmationReason: reason, riskLevel: .critical,
                    usedBackgroundAX: false, latencyMs: elapsedMs(since: stepStart)
                ))
                return results

            case .confirm(let reason, let risk):
                safetyGate.armConfirmation(
                    action: resolvedAction,
                    reason: reason,
                    riskLevel: risk,
                    snapshot: snapshot,
                    target: resolvedTarget
                )
                notify("\(reason) Say “allow once” or “deny”.")
                results.append(LylaControlStepResult(
                    tier: tier, action: resolvedAction, ok: false, message: reason,
                    requiresConfirmation: true, confirmationReason: reason, riskLevel: risk,
                    usedBackgroundAX: false, latencyMs: elapsedMs(since: stepStart)
                ))
                return results

            case .allow:
                let exec = executor(resolvedAction, mode, snapshot)
                notify(exec.message)
                results.append(LylaControlStepResult(
                    tier: tier, action: resolvedAction, ok: exec.ok, message: exec.message,
                    requiresConfirmation: false, confirmationReason: nil, riskLevel: nil,
                    usedBackgroundAX: exec.usedBackgroundAX, latencyMs: elapsedMs(since: stepStart)
                ))
                if !exec.ok { return results }
            }
        }

        return results
    }

    // MARK: - Esc Esc Emergency Stop Monitor

    private func installEscapeEmergencyStopMonitor() {
        guard escGlobalMonitor == nil, escLocalMonitor == nil else { return }
        escGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleKeyDown(event)
        }
        escLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleKeyDown(event)
            return event
        }
    }

    private func removeEscapeEmergencyStopMonitor() {
        if let g = escGlobalMonitor { NSEvent.removeMonitor(g); escGlobalMonitor = nil }
        if let l = escLocalMonitor { NSEvent.removeMonitor(l); escLocalMonitor = nil }
        escDetector.reset()
    }

    private func handleKeyDown(_ event: NSEvent) {
        guard event.keyCode == UInt16(kVK_Escape), event.modifierFlags.intersection([.command, .option, .control]).isEmpty else {
            return
        }
        if escDetector.registerEscape(at: ProcessInfo.processInfo.systemUptime) {
            emergencyStop(reason: "LYLA stopped (Esc Esc)")
        }
    }

    private func elapsedMs(since start: CFAbsoluteTime) -> Double {
        (CFAbsoluteTimeGetCurrent() - start) * 1000.0
    }
}
