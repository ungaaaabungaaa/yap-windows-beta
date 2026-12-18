import Foundation
import os

/// Invalidated synchronously by a privacy, focus or playback reset while
/// the hook queue rechecks its on-disk approval.
final class LylaRunPermit: Sendable {
    let voiceProof: LylaVoiceProof?
    init(voiceProof: LylaVoiceProof? = nil) { self.voiceProof = voiceProof }
    private let valid = OSAllocatedUnfairLock(initialState: true)
    func cancel() { valid.withLock { $0 = false } }
    func consume() -> Bool { valid.withLock { state in
        defer { state = false }
        return state
    } }
}

/// Only these scoped operations can be requested by hands-free commands.
/// The coordinator never chooses a new target for an existing draft.
protocol LylaTarget: Equatable, Sendable {
    associatedtype Button: Equatable
    var appLaunchOnly: Bool { get }
    func editorValue() -> String?
    func insert(_ body: String) -> Bool
    func sendButton() -> Button?
    func press(_ button: Button) -> Bool
    func visibleNarration() async -> String?
}

extension LylaTarget { var appLaunchOnly: Bool { false } }

protocol LylaPlayback: AnyObject {
    var playbackID: UInt64? { get }
    func readPrivately(_ text: String)
    func stopReading()
}

enum LylaNarrationStep: Sendable { case scan, play }

typealias LylaAssistant = LylaCoordinator<LylaFocus>

/// Called on the main thread. Async recognition and AX scans must revalidate their
/// original target and generation after suspension, even if cancellation was ignored.
final class LylaCoordinator<Target: LylaTarget>: @unchecked Sendable {
    let diagnostics = LylaDiagnostics()
    private let speaker: LylaPlayback
    private let focus: () -> Target?
    private let transcribe: @MainActor ([Float]) async throws -> Transcriber.Transcript?
    private let canRead: () -> Bool
    private let notify: (String) -> Void
    private let allowSend: Bool
    var customCommands: () -> [EventHook] = { [] }
    var verifySpeaker: @MainActor (LylaSpeaker, [Float]) async -> LylaSpeakerResult = {
        await LylaSpeakerVerifier.shared.verify($0, pcm: $1)
    }
    var verifyLauncher: @MainActor (LylaSpeaker, [Float], Range<Int>, TimeInterval?) async -> LylaSpeakerResult = {
        await LylaSpeakerVerifier.shared.verifyLauncher($0, pcm: $1, speech: $2, onset: $3)
    }
    var runCommand: (EventHook, [EventHook], LylaRunPermit) -> Void = { _, _, _ in }
    var authorizeNarration: @MainActor (EventHook, [EventHook], LylaRunPermit, LylaNarrationStep) async -> Bool = { _, _, _, _ in false }
    /// Optional opt-in fast local computer control hook (T0–T2 + SafetyGate). Runs only when
    /// built-in LYLA commands and approved custom commands do not match and no send draft is pending.
    var handleComputerControl: (@MainActor (String) -> Bool)?
    /// Called on every LYLA reset so pending computer-control confirmations are immediately invalidated.
    var onComputerControlReset: (() -> Void)?
    private var permit: LylaRunPermit?
    private let clock: () -> TimeInterval
    private var gate = LylaUtterance()
    private var origin: Target?
    private var commands = LylaCommands<Target>()
    private var button: Target.Button?
    private var epoch = 0
    private var reading: UInt64?
    private var readingScreen = false
    private var listenFrom: TimeInterval = 0
    private var lastChunk: TimeInterval?
    private var monitor: Timer?
    private(set) var operation: Task<Void, Never>?

    init(speaker: LylaPlayback, allowSend: Bool, focus: @escaping () -> Target?,
         transcribe: @escaping @MainActor ([Float]) async throws -> Transcriber.Transcript?, canRead: @escaping () -> Bool,
         notify: @escaping (String) -> Void, clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.speaker = speaker
        self.focus = focus
        self.transcribe = transcribe
        self.canRead = canRead
        self.allowSend = allowSend
        self.notify = notify
        self.clock = clock
    }

    func reset() {
        permit?.cancel()
        permit = nil
        epoch &+= 1
        operation?.cancel()
        operation = nil
        gate = LylaUtterance()
        origin = nil
        lastChunk = nil
        commands = LylaCommands()
        button = nil
        monitor?.invalidate()
        monitor = nil
        if let reading, reading == speaker.playbackID { speaker.stopReading() }
        reading = nil
        readingScreen = false
        listenFrom = clock() + 1
        onComputerControlReset?()
    }

    func playbackChanged() {
        // Pause and rate changes preserve ownership. A replacement belongs to the user.
        if let reading, reading == speaker.playbackID { return }
        reset()
    }

    private func watch(_ target: Target) {
        origin = target
        monitor?.invalidate()
        let timer = Timer(timeInterval: 0.35, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            self.revalidate()
        }
        monitor = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func revalidate() {
        guard let origin, origin == focus(), reading == speaker.playbackID,
              !readingScreen || canRead() else {
            if gate.active || operation != nil { diagnostics.record(.interrupted) }
            reset()
            return
        }
        commands.invalidate(unless: origin, now: clock())
        if !commands.pending && reading == nil && operation == nil && !gate.active {
            button = nil
            self.origin = nil
            monitor?.invalidate()
            monitor = nil
        }
    }

    func ingest(_ samples: [Float], speech: Bool, blocked: Bool, suppressed: Bool, captured: TimeInterval) {
        let now = clock()
        // Never derive speech activity from a privacy-blocked microphone.
        if blocked && diagnostics.last != .blocked { diagnostics.record(.blocked) }
        guard !blocked, reading == speaker.playbackID, !suppressed || reading != nil else {
            reset()
            return
        }
        // HAL can deliver pre-roll in a batch. A stale quiet lead must never cancel
        // the next fresh wake phrase. A gap during a command discards the entire take.
        guard captured <= now, now - captured < 0.75 else {
            if gate.active || commands.pending || operation != nil { diagnostics.record(.interrupted); reset() }
            else { gate = LylaUtterance() }
            return
        }
        // The timestamp marks the end of the chunk. A follow-up cannot use any
        // speech queued before the insertion or the confirmation prompt finished.
        guard captured >= listenFrom + Double(samples.count) / 16000 else {
            if gate.active || (speech && commands.pending) { reset() }
            else { gate = LylaUtterance() }
            return
        }
        if operation != nil {
            if speech && reading == nil { diagnostics.record(.interrupted); reset() }
            return
        }
        if gate.active, let lastChunk, captured <= lastChunk || captured - lastChunk > 0.75 {
            reset()
            return
        }
        lastChunk = captured
        if speech && !gate.active {
            guard let target = focus(), origin == nil || target == origin else { diagnostics.record(.focus); reset(); return }
            commands.invalidate(unless: target, now: now)
            watch(target)
        }
        let wasActive = gate.active
        guard let pcm = gate.feed(samples, speech: speech, allowQuietAppLaunch: reading == nil && !commands.pending)
        else {
            if wasActive && !gate.active { diagnostics.record(gate.exceededLimit ? .tooLong : .unclear) }
            return
        }
        guard let target = origin, target == focus() else { diagnostics.record(.focus); reset(); return }
        let foregroundOnly = gate.foregroundOnly
        let speechRange = gate.speechRange
        let singleWordOnly = gate.singleWordOnly
        let appOnly = gate.appLaunchOnly || target.appLaunchOnly
        if appOnly {
            guard reading == nil, !commands.pending, customCommands().contains(where: {
                singleWordOnly ? $0.lyla?.isSingleWordLauncher == true : $0.lyla?.action == .app
            })
            else { diagnostics.record(.limited); return }
        }
        let ticket = epoch
        let playback = reading
        operation = Task { @MainActor [weak self, transcribe] in
            guard !Task.isCancelled else { return }
            let decoded = try? await transcribe(pcm)
            let transcript = decoded?.text
            guard let self, ticket == self.epoch, !Task.isCancelled else { return }
            defer { if ticket == self.epoch { self.operation = nil } }
            guard self.clock() - captured < 4, target == self.focus(), playback == self.speaker.playbackID else {
                self.diagnostics.record(.interrupted)
                self.reset()
                return
            }
            let intent = LylaIntent.admitted(transcript, duringPlayback: playback != nil)
            if playback != nil {
                if intent == .stop || intent == .cancel { self.reset() }
                return
            }
            // Built-in commands (especially dictate and confirm send) always win.
            // Never interpret a pending send response as a custom action.
            if intent == nil, !self.commands.pending, let transcript {
                let commands = self.customCommands()
                if !commands.isEmpty {
                    func current() -> Bool {
                        ticket == self.epoch && !Task.isCancelled && self.clock() - captured < 4 &&
                            self.speaker.playbackID == nil && target == self.focus() &&
                            self.customCommands() == commands
                    }
                    let (match, retryAudio, retryID) = await Task.detached(priority: .userInitiated) {
                        let match = LylaMatcher.match(transcript, rules: LylaTrigger.rules(commands))
                        let retryID = match == nil ? LylaForeground.heliumCandidate(transcript, commands: commands) : nil
                        let retry = match == nil && LylaForeground.canRetry(transcript) && commands.contains {
                            guard let trigger = $0.lyla, !appOnly || trigger.action == .app else { return false }
                            return LylaForeground.accepts(trigger, transcript: trigger.phrase)
                        }
                        let audio = retryID != nil && pcm.count <= 6 * TwoStageSpeechGate.chunkSamples
                            ? Array(repeating: Float(0), count: 640) + pcm :
                            (retry ? LylaForeground.enhance(pcm) : nil)
                        return (match, audio, retryID)
                    }.value
                    guard current() else { return }
                    var result = match
                    var heard = transcript
                    var onset = decoded?.singleWordStart
                    if let retryAudio {
                        guard let retry = try? await transcribe(retryAudio), current() else { return }
                        heard = retry.text
                        // Enhanced audio preserves timing. A padded retry does not.
                        onset = retryAudio.count == pcm.count ? retry.singleWordStart : nil
                        result = LylaMatcher.match(heard, rules: LylaTrigger.rules(commands))
                        // A noisy take may get the same isolated mishearing twice.
                        // Shift the full enhanced take by half a TDT frame, once.
                        if result == nil, let id = retryID, retryAudio.count == pcm.count,
                           LylaForeground.heliumCandidate(heard, commands: commands) == id {
                            let shifted = Array(repeating: Float(0), count: 640) + retryAudio
                            guard let last = try? await transcribe(shifted), current() else { return }
                            heard = last.text
                            onset = last.singleWordStart.map { $0 - 0.04 }
                            result = LylaMatcher.match(heard, rules: LylaTrigger.rules(commands))
                        }
                    }
                    if let result, let selected = commands.first(where: { $0.id == result.id }),
                       let trigger = selected.lyla,
                       retryID == nil || result.id == retryID,
                       retryAudio == nil || LylaForeground.accepts(trigger, transcript: heard),
                       !foregroundOnly || (trigger.action == .app && result.score == 1) ||
                           LylaForeground.accepts(trigger, transcript: heard),
                       !appOnly || (trigger.action == .app && result.score == 1),
                       !singleWordOnly || (trigger.isSingleWordLauncher &&
                           LylaMatcher.normalizedPhrase(heard) == LylaMatcher.normalizedPhrase(trigger.phrase)) {
                        var voiceProof: LylaVoiceProof?
                        if let required = trigger.speaker {
                            // A retry can only supply words. Verify the original microphone audio.
                            let verification: LylaSpeakerResult
                            if trigger.isSingleWordLauncher, result.score == 1,
                               LylaMatcher.normalizedPhrase(heard) == LylaMatcher.normalizedPhrase(trigger.phrase) {
                                verification = await self.verifyLauncher(required, pcm, speechRange, onset)
                            } else {
                                verification = await self.verifySpeaker(required, Array(pcm[speechRange]))
                            }
                            guard current() else { return }
                            switch verification {
                            case .verified(let proof) where proof.speaker == required: voiceProof = proof
                            case .tooShort: self.diagnostics.record(.speakerShort); return
                            case .unavailable: self.diagnostics.record(.speakerUnavailable); return
                            default: self.diagnostics.record(.speakerMismatch); return
                            }
                        }
                        if trigger.action.isNarration {
                            await self.narrate(target: target, ticket: ticket, command: selected,
                                               matching: commands, captured: captured, voiceProof: voiceProof)
                            return
                        }
                        self.reset()
                        let permit = LylaRunPermit(voiceProof: voiceProof)
                        self.permit = permit
                        self.diagnostics.record(.matched)
                        self.runCommand(selected, commands, permit)
                        return
                    }
                    if result != nil && (appOnly || foregroundOnly) {
                        self.diagnostics.record(.limited)
                        return
                    }
                }
            }
            if intent == nil, !self.commands.pending, !appOnly, !foregroundOnly,
               let transcript, !transcript.isEmpty,
               self.handleComputerControl?(transcript) == true {
                self.diagnostics.record(.matched)
                return
            }
            if intent == nil {
                if transcript?.isEmpty != false { self.diagnostics.record(.failed) }
                else { self.diagnostics.record(.noMatch) }
            }
            if !appOnly && !foregroundOnly { await self.perform(intent, target: target, ticket: ticket) }
        }
    }

    @MainActor private func perform(_ intent: LylaIntent?, target: Target, ticket: Int) async {
        let value: String?
        switch intent {
        case .dictate: value = target.editorValue()
        case .requestSend, .confirmSend:
            commands.invalidate(unless: target, now: clock())
            guard allowSend, commands.pending, button != nil else { reset(); return }
            value = target.editorValue()
        default: value = nil
        }
        let priorExpiry = commands.expiresAt
        let effect = commands.receive(intent, target: target, value: value, now: clock(), allowSend: allowSend)
        let armedButton = button
        button = nil
        switch effect {
        case .insert(let body):
            guard target.editorValue() == "", target == focus(), target.insert(body),
                  target == focus(), target.editorValue()?.utf8.elementsEqual(body.utf8) == true
            else { reset(); return }
            if allowSend { button = target.sendButton() }
            notify("Draft inserted")
            listenFrom = clock()
        case .ask:
            guard let armedButton, let priorExpiry, armedButton == target.sendButton(),
                  target == focus(), clock() < priorExpiry else { reset(); return }
            button = armedButton
            notify("Say “Hey Lyla, confirm send” within 8 seconds")
            listenFrom = clock()
        case .submit(let body):
            // AX round trips can outlast the remaining confirmation window.
            guard let armedButton, let priorExpiry, armedButton == target.sendButton(),
                  target.editorValue()?.utf8.elementsEqual(body.utf8) == true, target == focus(), clock() < priorExpiry
            else { reset(); return }
            if !target.press(armedButton) { notify("Couldn’t press Send") }
        case .read:
            await narrate(target: target, ticket: ticket)
        case .stop, .cancelled: reset()
        case .none: break
        }
    }

    @MainActor private func narrate(target: Target, ticket: Int, command: EventHook? = nil,
                                    matching snapshot: [EventHook] = [], captured: TimeInterval? = nil,
                                    voiceProof: LylaVoiceProof? = nil) async {
        defer {
            if ticket == epoch { diagnostics.record(reading == nil ? .declined : .reading) }
        }
        let screen = command == nil || command?.lyla?.action == .narrateScreen
        func current() -> Bool {
            ticket == epoch && !Task.isCancelled && speaker.playbackID == nil &&
                (!screen || canRead()) && target == focus() &&
                (command == nil || customCommands() == snapshot) &&
                (captured.map { clock() - $0 < 4 } ?? true)
        }
        func authorized(_ step: LylaNarrationStep) async -> Bool {
            guard let command else { return true }
            let check = LylaRunPermit(voiceProof: voiceProof)
            permit = check
            defer { if permit === check { permit = nil } }
            return await authorizeNarration(command, snapshot, check, step)
        }

        let text: String
        if screen {
            guard canRead() else {
                if command != nil { notify("Enable “Use what’s on screen” in Dictation") }
                return
            }
            guard await authorized(.scan), current() else { return }
            let visible = await target.visibleNarration()
            guard current() else { return }
            guard let visible else { notify("No readable text in this window"); return }
            // Format once before either local voice sees the screen. Saved
            // messages below are literal, and neither path needs an LLM.
            text = await Task.detached(priority: .userInitiated) {
                SpeechFormatter.cleanScreen(visible)
            }.value
            guard current() else { return }
            guard !text.isEmpty else { notify("No readable text in this window"); return }
        } else {
            guard let trigger = command?.lyla, trigger.action == .speak else { return }
            text = trigger.value
        }
        guard await authorized(.play), current() else { return }
        speaker.readPrivately(text)
        reading = speaker.playbackID
        readingScreen = screen && reading != nil
    }
}
