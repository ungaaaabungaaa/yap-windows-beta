import AppKit
import Combine
import DiveCore
import SwiftUI

/// Manages the floating bottom-center Pilot HUD panel.
/// Styled after OsmoDive's clean floating capsule overlay, adapted to Yap's paper, ink, and
/// `#FF5A1F` accent palette. Passes clicks through while listening or working, and becomes
/// interactive only when asking the user to confirm a risky step.
@MainActor
final class OsmoDiveHUDController {
    private let engine: OsmoEngine
    private let panel: NSPanel
    private let hostView: FirstClickHostingView<OsmoDiveHUDView>
    private var cancellables = Set<AnyCancellable>()
    private var hideWorkItem: DispatchWorkItem?
    private var lingerWorkItem: DispatchWorkItem?
    private var lastAnnouncedQuestion: String?
    private var activeScreen: NSScreen?

    init(engine: OsmoEngine) {
        self.engine = engine

        panel = OsmoHUDPanel(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 92),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.allowsToolTipsWhenApplicationIsInactive = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        hostView = FirstClickHostingView(rootView: OsmoDiveHUDView(engine: engine))
        hostView.sizingOptions = [.intrinsicContentSize]
        panel.contentView = hostView

        engine.$hud
            .combineLatest(engine.$isListening, engine.$isWorking)
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _, _ in
                self?.sync()
            }
            .store(in: &cancellables)

        sync()
    }

    deinit {
        hideWorkItem?.cancel()
        lingerWorkItem?.cancel()
    }

    /// Re-evaluates visibility, mouse interactivity, size, and bottom-center placement.
    func sync() {
        if let question = engine.hud.question, question != lastAnnouncedQuestion {
            announceAccessibility("Pilot asks: \(question)")
        }
        lastAnnouncedQuestion = engine.hud.question

        let visible = Self.shouldShowHUD(engine: engine)
        // Interactive when showing confirmation buttons OR the red stop button while working.
        panel.ignoresMouseEvents = (engine.hud.question == nil && !engine.isWorking && !engine.hud.running)

        guard visible else {
            lingerWorkItem?.cancel()
            lingerWorkItem = nil
            scheduleHide()
            return
        }

        hideWorkItem?.cancel()
        hideWorkItem = nil

        // Auto-dismiss transient .message / .stopped pills so they never linger forever.
        let phase = engine.hud.phase
        let isTransient = !engine.isListening && !engine.isWorking
            && !engine.hud.listening && !engine.hud.running
            && engine.hud.question == nil
            && (phase == .message || phase == .stopped)
        if isTransient {
            scheduleLingerClear(delay: engine.lastError != nil ? 4.5 : 2.5)
        } else {
            lingerWorkItem?.cancel()
            lingerWorkItem = nil
        }

        layoutAndPosition()
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    /// Immediately hides the panel.
    func hideImmediately() {
        hideWorkItem?.cancel()
        hideWorkItem = nil
        lingerWorkItem?.cancel()
        lingerWorkItem = nil
        activeScreen = nil
        panel.ignoresMouseEvents = true
        panel.orderOut(nil)
    }

    private func scheduleLingerClear(delay: TimeInterval) {
        lingerWorkItem?.cancel()
        let snapshotStatus = engine.hud.status
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lingerWorkItem = nil
            if !self.engine.isListening && !self.engine.isWorking
                && self.engine.hud.question == nil
                && self.engine.hud.status == snapshotStatus {
                self.engine.hud = HUDState()
            }
        }
        lingerWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func scheduleHide() {
        guard panel.isVisible, hideWorkItem == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.hideWorkItem = nil
            if !Self.shouldShowHUD(engine: self.engine) {
                self.activeScreen = nil
                self.panel.ignoresMouseEvents = true
                self.panel.orderOut(nil)
            }
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func layoutAndPosition() {
        // Measure at unconstrained max width so the pill never squishes when text or controls appear.
        hostView.frame = NSRect(x: 0, y: 0, width: 560, height: 320)
        hostView.layoutSubtreeIfNeeded()
        let fitting = hostView.fittingSize
        let width = max(200, min(560, ceil(fitting.width)))
        let height = max(84, min(320, ceil(fitting.height)))

        // Keep the display sticky while visible so Pilot's own pointer moves don't jump monitors.
        if !panel.isVisible || activeScreen == nil {
            activeScreen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        }
        let visible = (activeScreen ?? NSScreen.main)?.visibleFrame ?? .zero
        let frame = NSRect(
            x: round(visible.midX - width / 2),
            y: round(visible.minY + 6),
            width: width,
            height: height
        )
        if panel.frame != frame {
            panel.setFrame(frame, display: true)
        }
        hostView.frame = NSRect(origin: .zero, size: frame.size)
    }

    private func announceAccessibility(_ message: String) {
        guard let app = NSApp else { return }
        NSAccessibility.post(
            element: app,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ]
        )
    }

    static func shouldShowHUD(engine: OsmoEngine) -> Bool {
        engine.isListening
            || engine.isWorking
            || engine.hud.listening
            || engine.hud.running
            || engine.hud.question != nil
            || !engine.hud.rows.isEmpty
            || !engine.hud.status.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Never takes keyboard focus so automation and the user's cursor stay in the target app.
private final class OsmoHUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Sleek floating Pilot pill inspired by OsmoDive's Overlay, rendered in Yap's paper/ink/#FF5A1F palette.
struct OsmoDiveHUDView: View {
    @ObservedObject var engine: OsmoEngine
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isVisible: Bool {
        OsmoDiveHUDController.shouldShowHUD(engine: engine)
    }

    private var effectiveState: HUDState {
        var state = engine.hud
        if engine.isListening && !state.listening {
            state.listening = true
            if state.status.isEmpty { state.status = "Listening…" }
        }
        if engine.isWorking && !state.running {
            state.running = true
            if state.status.isEmpty { state.status = "Working…" }
        }
        return state
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            if isVisible {
                pillContent
                    .transition(
                        .asymmetric(
                            insertion: .scale(scale: 0.86, anchor: .bottom).combined(with: .opacity),
                            removal: .scale(scale: 0.92, anchor: .bottom).combined(with: .opacity)
                        )
                    )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.horizontal, 24)
        .padding(.top, 16)
        .padding(.bottom, 24)
        .animation(
            reduceMotion ? .easeInOut(duration: 0.16) : .spring(response: 0.3, dampingFraction: 0.84),
            value: isVisible
        )
        .animation(
            reduceMotion ? .easeInOut(duration: 0.14) : .spring(response: 0.28, dampingFraction: 0.84),
            value: effectiveState
        )
    }

    private var pillContent: some View {
        let state = effectiveState
        let ink = Palette.ink(scheme)
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)

        return HStack(alignment: state.rows.isEmpty && state.question == nil ? .center : .top, spacing: 12) {
            OsmoHUDIndicator(phase: state.phase, reduceMotion: reduceMotion)
                .id(reduceMotion)
                .fixedSize()
                .padding(.top, state.rows.isEmpty && state.question == nil ? 0 : 1)

            VStack(alignment: .leading, spacing: 2.5) {
                Text(state.shown)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(
                        state.phase == .listening && (state.status == "Listening" || state.status == "Listening…")
                            ? ink.opacity(0.68)
                            : ink
                    )
                    .lineLimit(state.phase == .question ? 4 : 1)
                    .truncationMode(state.phase == .listening ? .head : .tail)
                    .fixedSize(horizontal: state.phase != .question, vertical: true)

                if let hint = state.hint, !hint.isEmpty {
                    Text(hint)
                        .font(.system(size: 11))
                        .foregroundStyle(ink.opacity(0.6))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                if !state.rows.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(state.rows) { row in
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(Palette.accent)
                                    .frame(width: 4.5, height: 4.5)
                                    .accessibilityHidden(true)
                                Text(row.text)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(ink.opacity(0.72))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                    }
                    .padding(.top, 2)
                }
            }
            .frame(maxWidth: 340, alignment: .leading)

            trailingView(for: state, ink: ink)
                .fixedSize()
        }
        .padding(.leading, 10)
        .padding(.trailing, state.phase == .question || state.phase == .working ? 10 : 16)
        .padding(.vertical, 9)
        .frame(minHeight: 46)
        .background(Palette.paper(scheme), in: shape)
        .overlay(
            shape.strokeBorder(
                state.phase == .working || state.phase == .listening || state.phase == .handsFree
                    ? Palette.accent.opacity(scheme == .dark ? 0.36 : 0.28)
                    : (scheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.08)),
                lineWidth: 0.75
            )
        )
        .shadow(
            color: .black.opacity(scheme == .dark ? 0.42 : 0.16),
            radius: 14,
            y: 5
        )
        .fixedSize()
    }

    @ViewBuilder
    private func trailingView(for state: HUDState, ink: Color) -> some View {
        switch state.phase {
        case .question:
            HStack(spacing: 6) {
                Button("No") {
                    engine.answerConfirmation(false)
                }
                .buttonStyle(MatteButtonStyle(prominent: false))
                .accessibilityHint("Decline this step")

                Button("Yes") {
                    engine.answerConfirmation(true)
                }
                .buttonStyle(MatteButtonStyle(prominent: true))
                .accessibilityHint("Allow this step")
            }
            .padding(.leading, 4)

        case .working:
            Button {
                engine.stopAll()
            } label: {
                ZStack {
                    Circle()
                        .fill(Color.red.opacity(scheme == .dark ? 0.22 : 0.14))
                    Circle()
                        .fill(Color.red)
                        .frame(width: 18, height: 18)
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(Color.white)
                        .frame(width: 7, height: 7)
                }
                .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop Pilot")
            .help("Stop Pilot (Esc or click)")

        default:
            EmptyView()
        }
    }
}

/// Round 28pt Pilot badge with sonar ripples (listening) and orbiting dual-ring ripple (working).
private struct OsmoHUDIndicator: View {
    let phase: HUDState.Phase
    let reduceMotion: Bool

    var body: some View {
        ZStack {
            Circle()
                .fill(Palette.accent.opacity(0.15))

            switch phase {
            case .listening, .handsFree:
                PilotSonarRipple(reduceMotion: reduceMotion)
            case .working:
                PilotOrbitRipple(reduceMotion: reduceMotion)
            case .question:
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Palette.accent)
            case .stopped:
                Image(systemName: "stop.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Palette.accent)
            case .message:
                Image(systemName: "cursorarrow.rays")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Palette.accent)
            }
        }
        .frame(width: 28, height: 28)
        .accessibilityHidden(true)
    }
}

/// Concentric expanding sonar ripples when Pilot is listening for a voice command.
private struct PilotSonarRipple: View {
    let reduceMotion: Bool
    @State private var ringA = false
    @State private var ringB = false

    var body: some View {
        ZStack {
            if !reduceMotion {
                Circle()
                    .stroke(Palette.accent, lineWidth: 1.5)
                    .frame(width: 24, height: 24)
                    .scaleEffect(ringA ? 1.0 : 0.32)
                    .opacity(ringA ? 0.0 : 0.7)

                Circle()
                    .stroke(Palette.accent, lineWidth: 1.25)
                    .frame(width: 24, height: 24)
                    .scaleEffect(ringB ? 1.0 : 0.32)
                    .opacity(ringB ? 0.0 : 0.6)
            }

            Circle()
                .fill(Palette.accent)
                .frame(width: 7.5, height: 7.5)
        }
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeOut(duration: 1.2).repeatForever(autoreverses: false)) {
                ringA = true
            }
            withAnimation(.easeOut(duration: 1.2).repeatForever(autoreverses: false).delay(0.6)) {
                ringB = true
            }
        }
    }
}

/// Dual-ring orbiting ripple when Pilot is thinking or controlling the Mac.
private struct PilotOrbitRipple: View {
    let reduceMotion: Bool
    @State private var spin = false
    @State private var breathe = false

    var body: some View {
        if reduceMotion {
            Image(systemName: "cursorarrow.rays")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Palette.accent)
        } else {
            ZStack {
                Circle()
                    .stroke(Palette.accent, lineWidth: 1.2)
                    .frame(width: 24, height: 24)
                    .scaleEffect(breathe ? 1.0 : 0.62)
                    .opacity(breathe ? 0.06 : 0.34)

                Circle()
                    .trim(from: 0.0, to: 0.38)
                    .stroke(Palette.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .frame(width: 15, height: 15)
                    .rotationEffect(.degrees(spin ? 360 : 0))

                Circle()
                    .trim(from: 0.5, to: 0.78)
                    .stroke(Palette.accent.opacity(0.55), style: StrokeStyle(lineWidth: 1.75, lineCap: .round))
                    .frame(width: 15, height: 15)
                    .rotationEffect(.degrees(spin ? 360 : 0))

                Circle()
                    .fill(Palette.accent)
                    .frame(width: 4, height: 4)
            }
            .onAppear {
                withAnimation(.linear(duration: 0.95).repeatForever(autoreverses: false)) {
                    spin = true
                }
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                    breathe = true
                }
            }
        }
    }
}
