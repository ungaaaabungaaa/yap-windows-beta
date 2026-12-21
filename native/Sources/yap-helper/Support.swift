import Foundation
import ServiceManagement

enum Paths {
    static let home = FileManager.default.homeDirectoryForCurrentUser

    static let config = home.appendingPathComponent(".config/yap/config.json")
    static let support = home.appendingPathComponent("Library/Application Support/yap", isDirectory: true)
    static let state = support.appendingPathComponent("state.json")
    static let history = support.appendingPathComponent("history.jsonl")
    static let log = home.appendingPathComponent("Library/Logs/yap/yap.log")
    /// Diagnostic lines sent by paired iPhones, written only by iPhone Sync (mode 0600, rotated at 5 MB).
    static let phoneLog = home.appendingPathComponent("Library/Logs/yap/iphone.log")
    /// Local event hooks, written only by the Swift binary (sidecar lock + atomic rename, mode 0600).
    static let hooks = home.appendingPathComponent(".config/yap/hooks.json")
    /// Non-unlinked sidecar `flock` file that serializes every `hooks.json` writer.
    static let hooksLock = home.appendingPathComponent(".config/yap/.hooks.lock")
    /// Append-only JSONL log of hook runs (rotated at 2 MB).
    static let hookHistory = support.appendingPathComponent("hooks-history.jsonl")
    /// Append-only daily JSONL resource usage telemetry (`YYYY-MM-DD.jsonl`, 7-day retention).
    static let telemetry = support.appendingPathComponent("telemetry", isDirectory: true)

    static func ensureDirectories() {
        for url in [support, log.deletingLastPathComponent(), config.deletingLastPathComponent()] {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }
}

enum LoginItem {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    static var statusDescription: String {
        switch SMAppService.mainApp.status {
        case .enabled: return "Enabled"
        case .requiresApproval: return "Needs approval in System Settings"
        case .notRegistered, .notFound: return "Off"
        @unknown default: return "Unknown"
        }
    }

    @discardableResult
    static func setEnabled(_ enabled: Bool) -> Error? {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return nil
        } catch {
            Log.info("login item \(enabled ? "enable" : "disable") failed: \(error.localizedDescription)")
            return error
        }
    }
}

enum SystemChecks {
    /// Reads macOS Keyboard → "Press 🌐 key to": 0 = Do Nothing, 1 = Change Input Source, 2 = Emoji, 3 = Dictation.
    static var fnKeyUsageType: Int {
        guard let suite = UserDefaults(suiteName: "com.apple.HIToolbox"),
              let raw = suite.object(forKey: "AppleFnUsageType")
        else { return 0 }
        if let value = raw as? Int { return value }
        if let value = raw as? NSNumber { return value.intValue }
        return 0
    }

    static var isFnKeyFree: Bool { fnKeyUsageType == 0 }
}

/// Hard safety net: while running under XCTest, nothing may read-modify-write the user's real
/// `~/Library/Application Support/yap` data (a test once swept and rewrote real Meetings).
enum TestDataGuard {
    /// True inside an XCTest host (`XCTestConfigurationFilePath` is set by Xcode / `xctest`;
    /// `swift test` may not set it, so a loaded `XCTestCase` class counts too).
    static let isRunningUnderXCTest: Bool =
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil

    /// True when `url` is the real Yap support directory or anything inside it.
    static func isInsideRealSupportDirectory(_ url: URL) -> Bool {
        let support = Paths.support.standardizedFileURL.resolvingSymlinksInPath().path
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        return path == support || path.hasPrefix(support + "/")
    }

    /// Whether maintenance (crash sweep, clock repair, recovery) must refuse to touch `url`.
    static func refusesToTouch(_ url: URL, underTest: Bool = isRunningUnderXCTest) -> Bool {
        underTest && isInsideRealSupportDirectory(url)
    }
}

/// Pipe drains that can never spin on EOF.
///
/// A `FileHandle.readabilityHandler` that keeps reading `availableData` after the writer
/// closes is re-invoked forever with empty data, pinning a `com.apple.NSFileHandle.fd_monitoring`
/// thread at 100% CPU. Every drain installed through here self-detaches on EOF, and
/// `detach(_:)` lets owners clear the handler deterministically when they tear the child down.
enum PipeDrain {
    /// Installs a handler on `handle` that forwards non-empty chunks to `onData` (or discards
    /// them) and removes itself the moment EOF (empty `availableData`) is observed.
    static func install(on handle: FileHandle, onData: ((Data) -> Void)? = nil) {
        handle.readabilityHandler = { fh in
            let data = fh.availableData
            if data.isEmpty {
                fh.readabilityHandler = nil
                return
            }
            onData?(data)
        }
    }

    /// Clears any readability handler on `handle`. Safe to call repeatedly or with `nil`.
    static func detach(_ handle: FileHandle?) {
        handle?.readabilityHandler = nil
    }
}

enum Log {
    private static let queue = DispatchQueue(label: "yap.log")
    private static let maxLogBytes: UInt64 = 5 * 1024 * 1024
    private static var fileHandle: FileHandle?
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    /// When true, lines are appended to `Paths.log` as well as stderr.
    static var writesToFile = false

    static func info(_ message: String) {
        queue.async {
            let line = "\(formatter.string(from: Date())) \(message)\n"
            let data = Data(line.utf8)
            FileHandle.standardError.write(data)
            guard writesToFile else { return }
            appendToLogFile(data)
        }
    }

    private static func appendToLogFile(_ data: Data) {
        let fm = FileManager.default
        let url = Paths.log
        // Rotate at 5 MB so yap.log never grows unboundedly.
        if let attrs = try? fm.attributesOfItem(atPath: url.path),
            let size = attrs[.size] as? NSNumber, size.uint64Value >= maxLogBytes
        {
            try? fileHandle?.close()
            fileHandle = nil
            let rotated = url.deletingLastPathComponent().appendingPathComponent("yap.log.1")
            try? fm.removeItem(at: rotated)
            try? fm.moveItem(at: url, to: rotated)
        }

        if fileHandle == nil || !fm.fileExists(atPath: url.path) {
            try? fileHandle?.close()
            fileHandle = nil
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !fm.fileExists(atPath: url.path) {
                fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                _ = try? handle.seekToEnd()
                fileHandle = handle
            }
        }
        if let handle = fileHandle {
            do {
                try handle.write(contentsOf: data)
            } catch {
                try? handle.close()
                fileHandle = nil
            }
        }
    }
}

struct Config: Codable, Equatable {
    enum Mode: String, Codable, CaseIterable {
        case hold, toggle

        var label: String {
            switch self {
            case .hold: return "Hold to talk"
            case .toggle: return "Press to toggle"
            }
        }
    }

    enum Paste: String, Codable, CaseIterable {
        case auto, always, clipboard

        var label: String {
            switch self {
            case .auto: return "Auto (paste into text fields, copy otherwise)"
            case .always: return "Always paste"
            case .clipboard: return "Clipboard only"
            }
        }
    }

    /// How many hotkeys can start a dictation, the main one included.
    static let maxHotkeys = 5

    /// The main hotkey, the one menus and hints name.
    var hotkey = "fn"
    /// More hotkeys that also start a dictation, up to `maxHotkeys - 1` of them.
    var extraHotkeys: [String] = []
    /// Off from the menu bar switch or `yap off`: no hotkey, no screen reading, microphone released.
    var paused = false
    var mode = Mode.hold
    var model = ModelID.fluidPro.rawValue
    var paste = Paste.auto
    var format = true
    /// Use the on-device MLX language model (see `localLLMModel`) to format and polish dictation
    /// with app-aware tone. Enabled by default — speculative KV-cache + prompt-lookup decoding runs
    /// while you finish speaking (~0–16 ms at key-up).
    var localPolish = true
    /// Write a short on-device brief (summary, decisions, open questions, action items) into the
    /// meeting rail when a meeting ends and no agent has written panels.
    var meetingBrief = true
    var meetingAutoReminders = false
    var meetingReminderSync = false
    /// On-device language model for polish, Read Aloud rewording, titles, and moments. `.auto` picks
    /// by this Mac's memory (Qwen 3.5 0.8B under 16 GB, Gemma 4 E2B otherwise).
    var localLLMModel = LocalLLMModelChoice.auto
    /// Chosen 3-tier local model storage pack (`core`, `smart`, or `studio`). Nil until the user
    /// confirms a tier in Onboarding or Settings → Models (defaults to the hardware recommendation).
    var selectedModelTier: ModelStorageTier? = nil
    /// Inverse text normalization: write spoken amounts, dates, and percentages the way people type
    /// them ("five dollars and fifty cents" → "$5.50") with a native ~0.1 ms pass. Code identifiers,
    /// file names, and URLs are never touched.
    var enableITN = true
    var restoreClipboard = true
    /// When no text input is focused in Auto mode, copy dictated text to the clipboard automatically.
    /// When false, leaves the clipboard untouched and shows an interactive Copy button on the HUD pill.
    var autoCopyWhenNoField = true
    var trailingSpace = true
    /// Stream stabilized words directly into the focused input while holding the hotkey without
    /// touching the clipboard ("Type as you speak"). Opt-in while users try it.
    var liveTypeAsYouSpeak = false
    /// Sweep a warm golden-amber Liquid Ink Shimmer across each newly live-typed word (word-only;
    /// never draws a synthetic caret). Disabled by default so live typing stays zero-overhead.
    var typingShimmerAnimation = false
    var sounds = true
    var hud = true
    var history = true
    /// Bundle identifiers of apps where Yap presses Return after pasting; "*" means every app.
    var sendApps: [String] = []
    /// Read the words on screen and listen for them, so names and jargon come out right.
    var screenContext = true
    /// Watch briefly after pasting and automatically learn spelling fixes you make.
    var learnFromEdits = true
    /// Check GitHub Releases in the background and notify when a newer version is available.
    var checkForUpdates = true
    /// Automatically download, verify, install, and relaunch when a newer release is found.
    var autoUpdate = true
    /// Words to always listen for, in addition to those on screen.
    var vocabulary: [String] = []
    /// Log extra detail, including the words picked from the screen. Off by default.
    var debug = false
    var replacements: [String: String] = [:]
    /// Spoken trigger → expansion text, shared with a paired iPhone. Applied like a replacement
    /// (an explicit `replacements` entry for the same phrase wins).
    var snippets: [String: String] = [:]
    /// Enable trailing spoken voice commands (e.g. "send message" presses Return automatically).
    var voiceCommandsEnabled = true
    /// User-configurable spoken voice commands triggered at the end of a dictation take.
    var voiceCommands: [VoiceCommandRule] = VoiceCommandRule.defaults
    /// Automatically detect Online Call vs Room Mic (captures call audio while ignoring music/media apps).
    var meetingCaptureAuto = true
    /// Meeting recording capture mode when `meetingCaptureAuto` is off ("dual-channel" = mic + system audio, "single-mic" = room meeting).
    var meetingCaptureMode = MeetingCaptureMode.dualChannel
    /// Meeting language mode ("auto", "en", or "multilingual" for Hinglish / code-switching).
    var meetingLanguage = MeetingLanguageMode.auto
    /// ASR model used when finalizing meeting recordings.
    var meetingASRModel = MeetingASREngineID.fluidPro.rawValue
    /// Speaker diarizer used when finalizing meeting recordings.
    var meetingDiarizer = MeetingDiarizerID.nemotron3Rolling.rawValue
    /// Tag each finalized meeting turn with an emotion (SenseVoice on the Neural Engine) and draw a
    /// Mood ribbon above the timeline. Enabled by default; downloads SenseVoice in the background.
    var meetingEmotionHeatmap = true
    /// Clean noisy-room audio with LocalVQE before diarization and transcription (stored audio is
    /// never modified). Enabled by default; runs once the LocalVQE model is downloaded.
    var meetingDenoiseBeforeTranscribe = true
    /// Speaker embedder for cross-slice speaker stitching: "auto" (CAM++ when downloaded, else
    /// WeSpeaker), "campplus", or "wespeaker". Saved Voice IDs always stay WeSpeaker.
    var meetingSpeakerEmbedder = "auto"
    /// How readily enrolled voices are auto-labeled in meetings and Ambient: `strict`, `balanced`
    /// (default) or `relaxed`. Unsure matches show the assumed name with a `?` to confirm.
    var speakerMatchSensitivity = SpeakerMatchSensitivity.balanced

    /// Exclude private hold-to-talk dictations made during a meeting from the "You" transcript.
    var meetingExcludeDictation = true
    /// Optional global shortcut to start/stop meeting recording (e.g. "double:right_option", "f19").
    var meetingHotkey: String? = "double:right_option"
    /// Optional global shortcut to read the clipboard aloud (or stop reading if active).
    var readClipboardHotkey: String? = "right_option"
    /// Optional shortcut that drops an instant timestamped bookmark while a meeting records.
    /// Only intercepted during a live meeting; otherwise the keys reach other apps untouched.
    var meetingBookmarkHotkey: String? = "right_command"
    /// Optional shortcut that drops a bookmark and opens the Quick-Note composer during a meeting.
    var meetingNoteHotkey: String? = "double:right_command"
    /// Optional global shortcut for Speak-an-Image (`⌥⇧I` by default, `FLUX.2-Klein-4B-4bit`).
    var speakImageHotkey: String? = "option+shift+i"
    /// Optional global shortcut for Quick Catch-Up (5 / 10 / 15 min summary floating panel).
    /// Supports any `HotkeySpec` (single chord, single/double/triple modifier tap, or mouse click).
    var recapHotkey: String? = nil
    /// Default lookback window in minutes for Quick Catch-Up (`5`, `10`, or `15`; defaults to `5`).
    var recapWindowMinutes: Int = 5

    static let allowedRecapWindows: [Int] = [5, 10, 15]

    /// Normalizes a Quick Catch-Up lookback duration to one of the supported presets (`5`, `10`, `15`).
    static func clampedRecapWindowMinutes(_ minutes: Int) -> Int {
        if minutes <= 7 { return 5 }
        if minutes <= 12 { return 10 }
        return 15
    }
    /// Auto-generate per-day `512×512` square album art in Ambient Timeline when `FLUX.2-Klein-4B-4bit` is installed.
    var ambientAlbumArtEnabled = true
    /// Auto-generate per-meeting `512×512` square cover art when `FLUX.2-Klein-4B-4bit` is installed.
    var meetingAlbumArtEnabled = true
    /// Auto-generate persona `512×512` square cover art in Voice Vibes when `FLUX.2-Klein-4B-4bit` is installed.
    var vibeAlbumArtEnabled = true
    /// Curated Home `B. Horizon` daily cover aesthetic (5 approved options; defaults to `.thermalGlass`).
    var homeCoverAesthetic: HomeCoverAesthetic = .default
    /// Preferred narration playback speed (1.0, 1.25, 1.5, 1.75, 2.0).
    var speechRate: Double = 1.0
    /// Opt-in mood-tuned background music for long Read Aloud narrations (>20 s). Off by default.
    var narrationMusic = false
    /// Perceived background music loudness relative to voice: "subtle" (-15.0 dB, default), "balanced" (-11.0 dB), or "present" (-7.5 dB).
    var narrationMusicLevel: String = NarrationMusicLevel.default.rawValue
    /// Stored TTSEngineID for Read Aloud. Caramel also applies to private LYLA narration.
    var ttsEngine = TTSEngineID.default.rawValue
    var caramelAutomaticDelivery = true
    /// NeuTTS-2E emotion ("neutral", "happy", "sad", "angry", "surprised", "fearful", "disgusted").
    var ttsEmotion: String?
    /// Engine speaker/voice (NeuTTS: emily/paul/sophie/steven; Supertonic-3: f1–f5, m1–m5).
    var ttsSpeaker: String?
    /// ISO 639-1 language for Supertonic-3 / Chatterbox (e.g. "de", "fr").
    var ttsLanguage: String?
    /// Nearby: find other Yap Macs on this network for Voice ID sync and multi-mic rooms. Discovery
    /// runs on a background queue and starts only after the walkthrough has explained it.
    var collabEnabled = true
    /// Advertise this Mac to nearby Yap Macs (browsing still works when off).
    var collabVisible = true
    /// Name other Macs see after connecting. Empty means the macOS user's first name.
    var collabDisplayName = ""
    /// Let Trusted Macs connect without an Allow prompt.
    var collabAutoAcceptTrusted = false
    /// In a room, also share this Mac's call audio (system audio) with the host.
    var collabShareSystemAudio = true
    /// After a shared room meeting, share and apply names and voice samples for the people who spoke
    /// in it (only confident matches, never the rest of the voiceprint library).
    var collabAutoSyncRoomSpeakers = true
    /// Only let a Mac join after this Mac heard its Yap Chime or spoken words (or you typed the code
    /// shown on it). Off: you may also allow an unverified Mac.
    var collabRequireSameRoom = true
    /// iPhone Sync: run the local `_yap-sync._tcp` server so a paired iPhone can sync dictations,
    /// vocabulary, snippets and recent turns over Wi-Fi or Tailscale. Off until the user turns it
    /// on or pairs an iPhone.
    var phoneSyncEnabled = false
    /// iPhone Sync: let a paired iPhone type an Action Button dictation into the text input that
    /// has keyboard focus on this Mac. Only matters while `phoneSyncEnabled` is on.
    var phoneSyncAutoPasteEnabled = true
    /// iPhone Sync: let a paired iPhone send its audio or text to this Mac's speech models and
    /// local LLM, and get the transcript back. Only matters while `phoneSyncEnabled` is on.
    var phoneSyncComputeEnabled = true
    /// Opt-in Always-On Ambient recording (VAD-gated episodes, AirPods HFP protected, local-only).
    var ambientEnabled = false
    // Independent opt-ins. Disabling the assistant revokes send & computer-control permissions.
    var lylaEnabled = false {
        didSet {
            if !lylaEnabled {
                lylaAllowSend = false
                lylaComputerControlEnabled = false
            }
        }
    }
    var lylaAllowSend = false
    /// Opt-in fast zero-LLM local computer control for LYLA (T0–T2 + deterministic SafetyGate).
    var lylaComputerControlEnabled = false
    /// Delegation mode for LYLA Computer Control (defaults to `.assist`: safe nav/scroll/tile/open run immediately; clicks/typing confirm).
    var lylaComputerControlMode: LylaControlMode = .assist
    /// Defer background ambient finalization when on battery below 30% or macOS thermal state >= serious.
    var ambientDeferOnBatteryThermal = true
    /// Headphones-On Awareness: spot door knocks, alarms, phone rings, and someone calling your name while Ambient is on.
    var ambientRoomAlerts = true
    var ambientLiveSearch = false
    var ambientSearchTopics = false
    var meetingQuestionSearch: MeetingQuestionMode = .off
    var ambientSearchOwnerID = ""
    var ambientLocalAnswers = true
    var ambientWebSearch = false {
        didSet { if !ambientWebSearch { ambientWebAnswers = false } }
    }
    // A previous opt-in only approved opening a query on click.
    var ambientWebAnswers = false
    var ambientWebEngine: AmbientWebEngine = .duckDuckGo
    /// Optional extra comma-separated wake names for Ambient name-call alerts (in addition to your Voice ID name).
    var ambientAlertNames = ""
    /// Automatically extract spoken commitments ("I'll send…", "Remind me to…") into Home → Open Loops.
    var ambientExtractOpenLoops = true
    /// Opt-in rolling 15-minute local transcript at `~/.yap/ambient/recent.md` for coding agents (scrubbed on Privacy Mute / Forget).
    var ambientAgentContext = false
    /// Bundle identifiers of apps excluded from ambient system-audio capture (in addition to default media apps).
    var ambientExcludedApps: [String] = []
    /// Encrypt Ambient moments on disk with this Mac's Secure Enclave chip (Apple Silicon / T2)
    /// and require Touch ID per access to decrypt and view.
    var ambientEncryptWithSecureEnclave = false
    /// Broadcast a lightweight Bonjour/AWDL presence flag (`amb=1`) while Ambient is actively
    /// listening so nearby Yap users know and can self-mute without pairing.
    var broadcastAmbientPresence = true
    /// Total disk budget (GB) for stored meeting & ambient audio. Oldest unpinned audio is evicted first;
    /// transcripts, notes, moments, and waveforms are always preserved.
    var meetingStorageBudgetGB: Double = 2.0
    /// Optional audio retention age limit in days (`0` = keep audio until disk budget is reached).
    var meetingAudioRetentionDays: Int = 0
    /// Configurable coding-agent detection and global `SKILL.md` installation settings.
    var agentSkills = AgentSkillConfig()
    /// Master kill switch for local event hooks (in addition to `hooks.json` fail-closed state).
    var hooksEnabled = true
    /// Optional user-configured custom URL schemes allowed in meeting agent panel links
    /// (beyond the default safe set: `https`, `http`, `mailto`). E.g. `["linear", "obsidian", "slack"]`.
    var allowedAgentURLSchemes: [String] = []
    /// OsmoDive voice/text computer-use agent configuration.
    var osmoDive = OsmoDiveConfig()

    init() {}

    // Every key is optional and decoded resiliently so a single malformed key (e.g. from a hand
    // edit) falls back to its default without wiping unrelated privacy settings like history=false.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func decode<T: Decodable>(_ type: T.Type, forKey key: CodingKeys, default fallback: T) -> T {
            do {
                return try c.decodeIfPresent(type, forKey: key) ?? fallback
            } catch {
                Log.info("config: ignoring invalid value for \"\(key.stringValue)\" (\(error.localizedDescription))")
                return fallback
            }
        }
        hotkey = decode(String.self, forKey: .hotkey, default: hotkey)
        extraHotkeys = decode([String].self, forKey: .extraHotkeys, default: extraHotkeys)
        paused = decode(Bool.self, forKey: .paused, default: paused)
        mode = decode(Mode.self, forKey: .mode, default: mode)
        model = decode(String.self, forKey: .model, default: model)
        paste = decode(Paste.self, forKey: .paste, default: paste)
        format = decode(Bool.self, forKey: .format, default: format)
        localPolish = decode(Bool.self, forKey: .localPolish, default: localPolish)
        meetingAutoReminders = decode(Bool.self, forKey: .meetingAutoReminders, default: false)
        meetingReminderSync = decode(Bool.self, forKey: .meetingReminderSync, default: false)
        meetingBrief = decode(Bool.self, forKey: .meetingBrief, default: meetingBrief)
        localLLMModel = decode(LocalLLMModelChoice.self, forKey: .localLLMModel, default: localLLMModel)
        selectedModelTier = decode(ModelStorageTier?.self, forKey: .selectedModelTier, default: nil)
        enableITN = decode(Bool.self, forKey: .enableITN, default: enableITN)
        restoreClipboard = decode(Bool.self, forKey: .restoreClipboard, default: restoreClipboard)
        autoCopyWhenNoField = decode(Bool.self, forKey: .autoCopyWhenNoField, default: autoCopyWhenNoField)
        trailingSpace = decode(Bool.self, forKey: .trailingSpace, default: trailingSpace)
        liveTypeAsYouSpeak = decode(Bool.self, forKey: .liveTypeAsYouSpeak, default: liveTypeAsYouSpeak)
        typingShimmerAnimation = decode(Bool.self, forKey: .typingShimmerAnimation, default: typingShimmerAnimation)
        sounds = decode(Bool.self, forKey: .sounds, default: sounds)
        hud = decode(Bool.self, forKey: .hud, default: hud)
        history = decode(Bool.self, forKey: .history, default: history)
        sendApps = decode([String].self, forKey: .sendApps, default: sendApps)
        screenContext = decode(Bool.self, forKey: .screenContext, default: screenContext)
        learnFromEdits = decode(Bool.self, forKey: .learnFromEdits, default: learnFromEdits)
        checkForUpdates = decode(Bool.self, forKey: .checkForUpdates, default: checkForUpdates)
        autoUpdate = decode(Bool.self, forKey: .autoUpdate, default: autoUpdate)
        vocabulary = decode([String].self, forKey: .vocabulary, default: vocabulary)
        debug = decode(Bool.self, forKey: .debug, default: debug)
        replacements = decode([String: String].self, forKey: .replacements, default: replacements)
        snippets = decode([String: String].self, forKey: .snippets, default: snippets)
        phoneSyncEnabled = decode(Bool.self, forKey: .phoneSyncEnabled, default: false)
        phoneSyncAutoPasteEnabled = decode(Bool.self, forKey: .phoneSyncAutoPasteEnabled, default: true)
        phoneSyncComputeEnabled = decode(Bool.self, forKey: .phoneSyncComputeEnabled, default: true)
        voiceCommandsEnabled = decode(Bool.self, forKey: .voiceCommandsEnabled, default: voiceCommandsEnabled)
        voiceCommands = decode([VoiceCommandRule].self, forKey: .voiceCommands, default: voiceCommands)
        meetingCaptureAuto = decode(Bool.self, forKey: .meetingCaptureAuto, default: meetingCaptureAuto)
        meetingCaptureMode = decode(MeetingCaptureMode.self, forKey: .meetingCaptureMode, default: meetingCaptureMode)
        meetingLanguage = decode(MeetingLanguageMode.self, forKey: .meetingLanguage, default: meetingLanguage)
        meetingASRModel = decode(String.self, forKey: .meetingASRModel, default: meetingASRModel)
        meetingDiarizer = decode(String.self, forKey: .meetingDiarizer, default: meetingDiarizer)
        meetingEmotionHeatmap = decode(Bool.self, forKey: .meetingEmotionHeatmap, default: meetingEmotionHeatmap)
        meetingDenoiseBeforeTranscribe = decode(
            Bool.self, forKey: .meetingDenoiseBeforeTranscribe, default: meetingDenoiseBeforeTranscribe)
        meetingSpeakerEmbedder = MeetingSpeakerEmbedderChoice(
            configValue: decode(String.self, forKey: .meetingSpeakerEmbedder, default: meetingSpeakerEmbedder)
        ).rawValue
        speakerMatchSensitivity = decode(
            SpeakerMatchSensitivity.self, forKey: .speakerMatchSensitivity, default: speakerMatchSensitivity)
        meetingExcludeDictation = decode(Bool.self, forKey: .meetingExcludeDictation, default: meetingExcludeDictation)
        func optionalHotkey(_ key: CodingKeys, default fallback: String? = nil) -> String? {
            guard c.contains(key) else { return fallback }
            if (try? c.decodeNil(forKey: key)) == true { return nil }
            guard let raw = try? c.decodeIfPresent(String.self, forKey: key) else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        meetingHotkey = optionalHotkey(.meetingHotkey, default: meetingHotkey)
        readClipboardHotkey = optionalHotkey(.readClipboardHotkey, default: readClipboardHotkey)
        meetingBookmarkHotkey = optionalHotkey(.meetingBookmarkHotkey, default: meetingBookmarkHotkey)
        meetingNoteHotkey = optionalHotkey(.meetingNoteHotkey, default: meetingNoteHotkey)
        speakImageHotkey = optionalHotkey(.speakImageHotkey, default: speakImageHotkey)
        recapHotkey = optionalHotkey(.recapHotkey, default: recapHotkey)
        recapWindowMinutes = Self.clampedRecapWindowMinutes(
            decode(Int.self, forKey: .recapWindowMinutes, default: recapWindowMinutes))
        ambientAlbumArtEnabled = decode(Bool.self, forKey: .ambientAlbumArtEnabled, default: ambientAlbumArtEnabled)
        meetingAlbumArtEnabled = decode(Bool.self, forKey: .meetingAlbumArtEnabled, default: meetingAlbumArtEnabled)
        vibeAlbumArtEnabled = decode(Bool.self, forKey: .vibeAlbumArtEnabled, default: vibeAlbumArtEnabled)
        homeCoverAesthetic = decode(HomeCoverAesthetic.self, forKey: .homeCoverAesthetic, default: homeCoverAesthetic)
        let decodedRate = decode(Double.self, forKey: .speechRate, default: speechRate)
        speechRate = Double(Speaker.clampedRate(Float(decodedRate)))
        narrationMusic = decode(Bool.self, forKey: .narrationMusic, default: narrationMusic)
        narrationMusicLevel = NarrationMusicLevel(
            configValue: decode(String.self, forKey: .narrationMusicLevel, default: narrationMusicLevel)
        ).rawValue
        ttsEngine = decode(String.self, forKey: .ttsEngine, default: ttsEngine)
        caramelAutomaticDelivery = decode(Bool.self, forKey: .caramelAutomaticDelivery, default: true)
        ttsEmotion = decode(String?.self, forKey: .ttsEmotion, default: nil)
        ttsSpeaker = decode(String?.self, forKey: .ttsSpeaker, default: nil)
        ttsLanguage = decode(String?.self, forKey: .ttsLanguage, default: nil)
        collabEnabled = decode(Bool.self, forKey: .collabEnabled, default: collabEnabled)
        collabVisible = decode(Bool.self, forKey: .collabVisible, default: collabVisible)
        collabDisplayName = String(
            decode(String.self, forKey: .collabDisplayName, default: collabDisplayName)
                .trimmingCharacters(in: .whitespacesAndNewlines).prefix(48))
        collabAutoAcceptTrusted = decode(Bool.self, forKey: .collabAutoAcceptTrusted, default: collabAutoAcceptTrusted)
        collabShareSystemAudio = decode(Bool.self, forKey: .collabShareSystemAudio, default: collabShareSystemAudio)
        collabAutoSyncRoomSpeakers = decode(Bool.self, forKey: .collabAutoSyncRoomSpeakers, default: collabAutoSyncRoomSpeakers)
        collabRequireSameRoom = decode(Bool.self, forKey: .collabRequireSameRoom, default: collabRequireSameRoom)
        ambientEnabled = decode(Bool.self, forKey: .ambientEnabled, default: ambientEnabled)
        lylaEnabled = decode(Bool.self, forKey: .lylaEnabled, default: false)
        lylaAllowSend = lylaEnabled && decode(Bool.self, forKey: .lylaAllowSend, default: false)
        lylaComputerControlEnabled = lylaEnabled && decode(Bool.self, forKey: .lylaComputerControlEnabled, default: false)
        lylaComputerControlMode = decode(LylaControlMode.self, forKey: .lylaComputerControlMode, default: .assist)
        ambientDeferOnBatteryThermal = decode(
            Bool.self, forKey: .ambientDeferOnBatteryThermal, default: ambientDeferOnBatteryThermal)
        ambientSearchTopics = decode(Bool.self, forKey: .ambientSearchTopics, default: false)
        meetingQuestionSearch = decode(MeetingQuestionMode.self, forKey: .meetingQuestionSearch, default: .off)
        ambientLiveSearch = decode(Bool.self, forKey: .ambientLiveSearch, default: false)
        ambientSearchOwnerID = decode(String.self, forKey: .ambientSearchOwnerID, default: "")
        ambientLocalAnswers = decode(Bool.self, forKey: .ambientLocalAnswers, default: true)
        ambientWebSearch = decode(Bool.self, forKey: .ambientWebSearch, default: false)
        ambientWebAnswers = ambientWebSearch && decode(Bool.self, forKey: .ambientWebAnswers, default: false)
        ambientWebEngine = decode(AmbientWebEngine.self, forKey: .ambientWebEngine, default: .duckDuckGo)
        ambientRoomAlerts = decode(Bool.self, forKey: .ambientRoomAlerts, default: ambientRoomAlerts)
        ambientAlertNames = String(
            decode(String.self, forKey: .ambientAlertNames, default: ambientAlertNames)
                .trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        ambientExtractOpenLoops = decode(
            Bool.self, forKey: .ambientExtractOpenLoops, default: ambientExtractOpenLoops)
        ambientAgentContext = decode(
            Bool.self, forKey: .ambientAgentContext, default: ambientAgentContext)
        ambientExcludedApps = decode([String].self, forKey: .ambientExcludedApps, default: ambientExcludedApps)
        ambientEncryptWithSecureEnclave = decode(
            Bool.self, forKey: .ambientEncryptWithSecureEnclave, default: ambientEncryptWithSecureEnclave)
        broadcastAmbientPresence = decode(
            Bool.self, forKey: .broadcastAmbientPresence, default: broadcastAmbientPresence)
        let decodedBudget = decode(Double.self, forKey: .meetingStorageBudgetGB, default: meetingStorageBudgetGB)
        meetingStorageBudgetGB = max(0.5, min(100.0, decodedBudget))
        let decodedRetention = decode(Int.self, forKey: .meetingAudioRetentionDays, default: meetingAudioRetentionDays)
        meetingAudioRetentionDays = max(0, min(3650, decodedRetention))
        agentSkills = decode(AgentSkillConfig.self, forKey: .agentSkills, default: agentSkills)
        hooksEnabled = decode(Bool.self, forKey: .hooksEnabled, default: hooksEnabled)
        allowedAgentURLSchemes = decode([String].self, forKey: .allowedAgentURLSchemes, default: allowedAgentURLSchemes)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        osmoDive = decode(OsmoDiveConfig.self, forKey: .osmoDive, default: osmoDive)
    }

    /// The name other Macs see: the configured one, or the macOS user's first name.
    var resolvedCollabDisplayName: String {
        let trimmed = collabDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? CollabNames.defaultDisplayName : trimmed
    }

    var usesVocabulary: Bool { screenContext || !vocabulary.isEmpty }

    /// What dictation rewrites: snippets, then replacements on top so an explicit replacement for
    /// the same phrase wins.
    var effectiveReplacements: [String: String] {
        snippets.isEmpty ? replacements : snippets.merging(replacements) { _, replacement in replacement }
    }

    /// Every hotkey, the main one first. Setting it makes the first one the main hotkey and drops
    /// repeats, however they are spelled; an empty list falls back to fn.
    var hotkeys: [String] {
        get { [hotkey] + extraHotkeys }
        set {
            var unique: [String] = []
            for hotkey in newValue where !unique.contains(where: { HotkeySpec.same($0, hotkey) }) {
                unique.append(hotkey)
            }
            hotkey = unique.first ?? "fn"
            extraHotkeys = Array(unique.dropFirst().prefix(Self.maxHotkeys - 1))
        }
    }

    func sendsReturn(in bundleID: String?) -> Bool {
        sendApps.contains("*") || bundleID.map(sendApps.contains) == true
    }

    /// Updates one key in the config file, keeping everything else as the user wrote it.
    static func persist(_ key: String, _ value: Any, to url: URL = Paths.config) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let existing = (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) }
        var object = existing as? [String: Any] ?? [:]
        object[key] = value
        writeJSONDictionary(object, to: url)
    }

    static let defaultEnhancementsMigrationKey = "yap.migratedDefaultEnhancementsV1"
    static let defaultLocalPolishMigrationKey = "yap.migratedDefaultLocalPolishV1"
    static let pendingUpgradeNoticeKey = "yap.pendingDefaultUpgradeNotice"
    static let dataMigrationVersionKey = "yap.dataMigrationVersion"

    /// One-time migration for existing installs: turns on the new speculative MLX AI Polish flow
    /// and ensures non-experimental installs use the Most Accurate (`fluid-speech-pro`) default,
    /// returning a concise human-readable notice so the UI can inform the user that Yap switched.
    @discardableResult
    static func migrateDefaultLocalPolishIfNeeded(
        to url: URL = Paths.config,
        defaults: UserDefaults = .standard
    ) -> String? {
        guard !defaults.bool(forKey: defaultLocalPolishMigrationKey) else { return nil }
        defaults.set(true, forKey: defaultLocalPolishMigrationKey)
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        let oldPolish = (object["localPolish"] as? Bool) ?? false
        let oldModel = object["model"] as? String
        let isExperimental = oldModel == ModelID.canary.rawValue || oldModel == ModelID.lfm3.rawValue

        var switchedPolish = false
        var switchedModel = false

        if !oldPolish {
            object["localPolish"] = true
            switchedPolish = true
        }
        if let oldModel, !oldModel.isEmpty, oldModel != ModelID.fluidPro.rawValue, !isExperimental {
            object["model"] = ModelID.fluidPro.rawValue
            switchedModel = true
        }
        guard switchedPolish || switchedModel else { return nil }
        writeJSONDictionary(object, to: url)

        let notice: String
        if switchedModel && switchedPolish {
            notice = "Switched to Most Accurate + on-device AI Polish — speculative MLX cleanup now pastes in ~0–16 ms at key-up."
        } else if switchedModel {
            notice = "Switched to Most Accurate (Fluid Speech Pro) with speculative on-device AI Polish."
        } else {
            notice = "Turned on on-device AI Polish by default — speculative MLX cleanup now runs in ~0–16 ms at key-up."
        }
        defaults.set(notice, forKey: pendingUpgradeNoticeKey)
        return notice
    }

    /// One-time migration for existing installs created when Mood tagging and LocalVQE noise cleanup
    /// defaulted to `false`: turns both on once and persists to `config.json`, while honoring any
    /// later opt-out by the user.
    @discardableResult
    static func migrateDefaultEnhancementsIfNeeded(
        to url: URL = Paths.config,
        defaults: UserDefaults = .standard
    ) -> Bool {
        guard !defaults.bool(forKey: defaultEnhancementsMigrationKey) else { return false }
        defaults.set(true, forKey: defaultEnhancementsMigrationKey)
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return false }
        var changed = false
        if (object["meetingEmotionHeatmap"] as? Bool) != true {
            object["meetingEmotionHeatmap"] = true
            changed = true
        }
        if (object["meetingDenoiseBeforeTranscribe"] as? Bool) != true {
            object["meetingDenoiseBeforeTranscribe"] = true
            changed = true
        }
        if changed {
            writeJSONDictionary(object, to: url)
        }
        return changed
    }

    /// Writes the config atomically to `url`, preserving any unknown keys already present on disk.
    func save(to url: URL = Paths.config) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let existing = (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) }
        var object = existing as? [String: Any] ?? [:]
        if let encoded = try? JSONEncoder().encode(self),
            let dict = try? JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        {
            for (k, v) in dict { object[k] = v }
        }
        // Explicitly persist cleared optional hotkeys as `null` so absent-key defaults don't
        // resurrect a shortcut the user intentionally removed.
        if meetingHotkey == nil { object["meetingHotkey"] = NSNull() }
        if readClipboardHotkey == nil { object["readClipboardHotkey"] = NSNull() }
        if meetingBookmarkHotkey == nil { object["meetingBookmarkHotkey"] = NSNull() }
        if meetingNoteHotkey == nil { object["meetingNoteHotkey"] = NSNull() }
        if speakImageHotkey == nil { object["speakImageHotkey"] = NSNull() }
        if recapHotkey == nil { object["recapHotkey"] = NSNull() }
        Self.writeJSONDictionary(object, to: url)
    }

    private static func writeJSONDictionary(_ object: [String: Any], to url: URL) {
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        else { return }
        data.append(0x0A)
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static func load(from url: URL = Paths.config) -> Config {
        guard let data = try? Data(contentsOf: url) else { return Config() }
        do {
            return try JSONDecoder().decode(Config.self, from: data)
        } catch {
            Log.info("config: could not parse \(url.path) (\(error.localizedDescription)); using defaults")
            return Config()
        }
    }
}

/// Snapshot of the daemon that the `yap` CLI reads for `status` and `doctor`.
struct DaemonState: Codable, Equatable {
    var pid = ProcessInfo.processInfo.processIdentifier
    var phase = "starting"
    var model = ""
    var modelReady = false
    /// The main hotkey.
    var hotkey = ""
    /// Every hotkey Yap is listening for, the main one first.
    var hotkeys: [String] = []
    var hotkeyActive = false
    var paused = false
    var accessibility = false
    var microphone = "unknown"
    var error: String?
    var meetingRecording = false
    var meetingId: String?
    var meetingTitle: String?
    var meetingElapsedSeconds: Double?
    var meetingPhase: String?
    var ambientEnabled: Bool?
    var ambientPhase: String?
    var ambientRoute: String?

    func write() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(self) else { return }
        try? data.write(to: Paths.state, options: .atomic)
    }
}

struct HistoryTelemetry: Equatable, Sendable {
    var model: String?
    var path: String?
    var keyUpMs: Double?
    var tailMs: Double?
    var asrMs: Double?
    var formatMs: Double?
    var insertMs: Double?
    var speculateMs: Double?
    var silenceAtKeyUpMs: Double?
    var appBundleID: String?
    var handsFree: Bool?
    var lowLatencyAudio: Bool?
    var sent: Bool?
}

struct HistoryEntry: Codable, Identifiable, Equatable {
    let at: String
    let text: String
    let raw: String?
    let audioSeconds: Double?
    let transcribeMs: Double?
    let delivery: String
    let model: String?
    let path: String?
    let keyUpMs: Double?
    let tailMs: Double?
    let asrMs: Double?
    let formatMs: Double?
    let insertMs: Double?
    let speculateMs: Double?
    let silenceAtKeyUpMs: Double?
    let appBundleID: String?
    let handsFree: Bool?
    let lowLatencyAudio: Bool?
    let sent: Bool?
    let emotion: String?
    let emotionScore: Double?
    /// Speaker label when Voice ID detects someone else spoke this dictation (nil for your own takes).
    let speaker: String?
    /// False when Voice ID matched another speaker (or clearly not your enrolled Voice ID).
    let isYou: Bool?
    /// Sync identifier of a dictation that arrived from a paired device (nil for this Mac's own).
    let syncId: String?
    /// Identifier of the paired device the dictation came from.
    let syncDevice: String?
    /// Where on that device it was dictated: `keyboard`, `app` or `actionButton`.
    let syncSource: String?

    init(
        at: String, text: String, raw: String?, audioSeconds: Double?, transcribeMs: Double?, delivery: String,
        model: String? = nil, path: String? = nil, keyUpMs: Double? = nil, tailMs: Double? = nil,
        asrMs: Double? = nil, formatMs: Double? = nil, insertMs: Double? = nil, speculateMs: Double? = nil,
        silenceAtKeyUpMs: Double? = nil, appBundleID: String? = nil, handsFree: Bool? = nil,
        lowLatencyAudio: Bool? = nil, sent: Bool? = nil,
        emotion: String? = nil, emotionScore: Double? = nil,
        speaker: String? = nil, isYou: Bool? = nil,
        syncId: String? = nil, syncDevice: String? = nil, syncSource: String? = nil
    ) {
        self.at = at
        self.text = text
        self.raw = raw
        self.audioSeconds = audioSeconds
        self.transcribeMs = transcribeMs
        self.delivery = delivery
        self.model = model
        self.path = path
        self.keyUpMs = keyUpMs
        self.tailMs = tailMs
        self.asrMs = asrMs
        self.formatMs = formatMs
        self.insertMs = insertMs
        self.speculateMs = speculateMs
        self.silenceAtKeyUpMs = silenceAtKeyUpMs
        self.appBundleID = appBundleID
        self.handsFree = handsFree
        self.lowLatencyAudio = lowLatencyAudio
        self.sent = sent
        self.emotion = emotion
        self.emotionScore = emotionScore
        self.speaker = speaker
        self.isYou = isYou
        self.syncId = syncId
        self.syncDevice = syncDevice
        self.syncSource = syncSource
    }

    /// True unless Voice ID explicitly flagged this dictation as spoken by someone else.
    var isByMe: Bool { isYou != false }

    /// Typed mood when SenseVoice tagged this dictation clip.
    var parsedEmotion: MeetingEmotion? {
        emotion.flatMap(MeetingEmotion.init(rawValue:))
    }

    var id: String { "\(at)-\(text.prefix(24))" }

    var date: Date? {
        Self.dateParser.date(from: at)
    }

    /// Shared, since making a formatter costs far more than using one.
    private static let dateParser = ISO8601DateFormatter()
}

enum History {
    /// Serializes all `history.jsonl` reads and writes so concurrent `append` (at paste) and
    /// async `updateTags` (SenseVoice mood / Voice ID) can never race or lose a dictation.
    private static let ioQueue = DispatchQueue(label: "yap.history.io")
    private static let timestampLock = NSLock()
    private static let timestampFormatter = ISO8601DateFormatter()

    /// The most recent dictations, newest first.
    static func recent(_ limit: Int, from url: URL = Paths.history) -> [String] {
        entries(limit: limit, from: url).map(\.text)
    }

    /// Structured history entries, newest first. When `limit` is provided, reads only from the tail
    /// of the JSONL file so opening the menu or Settings stays fast even after thousands of takes.
    static func entries(limit: Int? = nil, from url: URL = Paths.history) -> [HistoryEntry] {
        ioQueue.sync {
            let rawLines: [String]
            if let limit {
                guard limit > 0 else { return [] }
                rawLines = readTailLines(limit: limit, from: url)
            } else {
                guard let contents = try? String(contentsOf: url, encoding: .utf8) else { return [] }
                rawLines = contents.split(separator: "\n").map(String.init)
            }
            let decoder = JSONDecoder()
            return rawLines.reversed().compactMap { line in
                try? decoder.decode(HistoryEntry.self, from: Data(line.utf8))
            }
        }
    }

    private static func readTailLines(limit: Int, from url: URL) -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        guard let fileSize = try? handle.seekToEnd(), fileSize > 0 else { return [] }

        let chunkSize: UInt64 = 64 * 1024
        var offset = fileSize
        var buffer = Data()
        var newlineCount = 0

        while offset > 0 && newlineCount <= limit {
            let toRead = min(chunkSize, offset)
            offset -= toRead
            guard (try? handle.seek(toOffset: offset)) != nil,
                let chunk = try? handle.read(upToCount: Int(toRead)), !chunk.isEmpty
            else { break }
            newlineCount += chunk.reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) }
            var combined = chunk
            combined.append(buffer)
            buffer = combined
        }

        // If we started mid-file, drop the potentially truncated first partial line.
        if offset > 0, let firstNewline = buffer.firstIndex(of: 0x0A) {
            buffer = buffer.subdata(in: buffer.index(after: firstNewline)..<buffer.endIndex)
        }
        let text = String(decoding: buffer, as: UTF8.self)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        return lines.suffix(limit).map(String.init)
    }

    static func clear(at url: URL = Paths.history) {
        ioQueue.sync {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Deletes a single matching dictation entry from `history.jsonl` cleanly.
    static func delete(_ entry: HistoryEntry, at url: URL = Paths.history) {
        ioQueue.sync {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
            let decoder = JSONDecoder()
            var removed = false
            let kept = text.split(separator: "\n", omittingEmptySubsequences: true).filter { line in
                if removed { return true }
                if let decoded = try? decoder.decode(HistoryEntry.self, from: Data(line.utf8)),
                   decoded.at == entry.at && decoded.text == entry.text
                {
                    removed = true
                    return false
                }
                return true
            }
            guard removed else { return }
            let out = kept.isEmpty ? "" : kept.joined(separator: "\n") + "\n"
            try? Data(out.utf8).write(to: url, options: .atomic)
        }
    }

    /// Updates `emotion` and `emotionScore` on an existing history line (matching `at` and `text`)
    /// so async post-paste SenseVoice mood tagging never delays dictation delivery.
    static func updateEmotion(
        at timestamp: String,
        text: String,
        emotion: String,
        score: Double,
        in url: URL = Paths.history
    ) {
        updateTags(at: timestamp, text: text, emotion: emotion, score: score, speaker: nil, isYou: nil, in: url)
    }

    /// Updates mood and/or Voice ID speaker metadata on a recently appended dictation entry off the hot path.
    static func updateTags(
        at timestamp: String,
        text: String,
        emotion: String? = nil,
        score: Double? = nil,
        speaker: String? = nil,
        isYou: Bool? = nil,
        in url: URL = Paths.history
    ) {
        guard emotion != nil || speaker != nil || isYou != nil else { return }
        ioQueue.sync {
            guard let contents = try? String(contentsOf: url, encoding: .utf8) else { return }
            var lines = contents.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            var updated = false
            for i in stride(from: lines.count - 1, through: 0, by: -1) {
                guard var obj = (try? JSONSerialization.jsonObject(with: Data(lines[i].utf8))) as? [String: Any],
                      obj["at"] as? String == timestamp,
                      obj["text"] as? String == text
                else { continue }
                if let emotion { obj["emotion"] = emotion }
                if let score { obj["emotionScore"] = (score * 1000).rounded() / 1000 }
                if let speaker { obj["speaker"] = speaker }
                if let isYou { obj["isYou"] = isYou }
                if let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
                   let serialized = String(data: data, encoding: .utf8)
                {
                    lines[i] = serialized
                    updated = true
                }
                break
            }
            guard updated else { return }
            let out = lines.joined(separator: "\n") + "\n"
            try? Data(out.utf8).write(to: url, options: .atomic)
        }
    }

    /// Adds dictations that arrived from a paired device, each at its place in time. Entries whose
    /// `syncId` is already in the file are skipped, so importing the same batch twice changes
    /// nothing. Returns how many were added.
    @discardableResult
    static func importSynced(_ incoming: [HistoryEntry], to url: URL = Paths.history) -> Int {
        let candidates = incoming.filter { $0.syncId?.isEmpty == false }
        guard !candidates.isEmpty else { return 0 }
        return ioQueue.sync {
            let contents = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            var lines = contents.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            let decoder = JSONDecoder()
            var known = Set<String>()
            for line in lines where line.contains("\"syncId\"") {
                if let id = (try? decoder.decode(HistoryEntry.self, from: Data(line.utf8)))?.syncId {
                    known.insert(id.lowercased())
                }
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            var fresh: [(at: String, line: String)] = []
            for entry in candidates {
                guard let id = entry.syncId?.lowercased(), known.insert(id).inserted,
                      let data = try? encoder.encode(entry), let line = String(data: data, encoding: .utf8)
                else { continue }
                fresh.append((entry.at, line))
            }
            guard !fresh.isEmpty else { return 0 }
            fresh.sort { $0.at < $1.at }

            func timestamp(_ line: String) -> String {
                (try? decoder.decode(HistoryEntry.self, from: Data(line.utf8)))?.at ?? ""
            }
            if let last = lines.last, fresh[0].at < timestamp(last) {
                // Something older than the newest line: merge by time, existing lines first on ties.
                let existing = lines.map { (at: timestamp($0), line: $0) }
                var merged: [String] = []
                merged.reserveCapacity(existing.count + fresh.count)
                var next = 0
                for item in existing {
                    while next < fresh.count, fresh[next].at < item.at {
                        merged.append(fresh[next].line)
                        next += 1
                    }
                    merged.append(item.line)
                }
                merged.append(contentsOf: fresh[next...].map(\.line))
                lines = merged
            } else {
                lines.append(contentsOf: fresh.map(\.line))
            }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let out = lines.joined(separator: "\n") + "\n"
            guard (try? Data(out.utf8).write(to: url, options: .atomic)) != nil else { return 0 }
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return fresh.count
        }
    }

    /// `raw` is the model's output, recorded only when formatting changed it.
    @discardableResult
    static func append(
        text: String, raw: String?, audioSeconds: Double, transcribeMs: Double, delivery: String,
        telemetry: HistoryTelemetry? = nil, to url: URL = Paths.history
    ) -> String {
        timestampLock.lock()
        let at = timestampFormatter.string(from: Date())
        timestampLock.unlock()
        let round1: (Double) -> Double = { ($0 * 10).rounded() / 10 }
        var entry: [String: Any] = [
            "at": at,
            "text": text,
            "audioSeconds": (audioSeconds * 100).rounded() / 100,
            "transcribeMs": transcribeMs.rounded(),
            "delivery": delivery,
        ]
        if let raw, raw != text { entry["raw"] = raw }
        if let t = telemetry {
            if let v = t.model { entry["model"] = v }
            if let v = t.path { entry["path"] = v }
            if let v = t.keyUpMs { entry["keyUpMs"] = round1(v) }
            if let v = t.tailMs { entry["tailMs"] = round1(v) }
            if let v = t.asrMs { entry["asrMs"] = round1(v) }
            if let v = t.formatMs { entry["formatMs"] = round1(v) }
            if let v = t.insertMs { entry["insertMs"] = round1(v) }
            if let v = t.speculateMs { entry["speculateMs"] = round1(v) }
            if let v = t.silenceAtKeyUpMs { entry["silenceAtKeyUpMs"] = round1(v) }
            if let v = t.appBundleID { entry["appBundleID"] = v }
            if let v = t.handsFree { entry["handsFree"] = v }
            if let v = t.lowLatencyAudio { entry["lowLatencyAudio"] = v }
            if let v = t.sent { entry["sent"] = v }
        }
        guard var data = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]) else { return at }
        data.append(0x0A)
        ioQueue.sync {
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: url)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
        }
        return at
    }
}

/// Versioned, idempotent background migration runner for local derived data (voiceprints,
/// speaker matching, Vibes personas, mood tags). Whenever a Yap update improves a local
/// algorithm and increments `currentVersion`, existing data is recalculated once automatically
/// in the background without blocking startup or overwriting user edits.
enum DataMigrationRunner {
    static let currentVersion = 1

    struct Report: Equatable, Sendable {
        let fromVersion: Int
        let toVersion: Int
        var repairedEmbeddingsSessions: Int = 0
        var backfilledVoiceprintSamples: Int = 0
        var retroactivelyUpdatedSessions: Int = 0
        var newlyLabeledSpeakers: Int = 0
        var newlySuggestedSpeakers: Int = 0
        var retiredAudiolessSessions: Int = 0
        var clearedStalePersonas: Bool = false
        var shouldTriggerMoodBackfill: Bool = false
    }

    @discardableResult
    static func runIfNeeded(
        sensitivity: SpeakerMatchSensitivity,
        defaults: UserDefaults = .standard,
        meetingsRoot: URL = MeetingStore.rootDirectory,
        personaCacheURL: URL = VibePersonaGenerator.defaultCacheURL,
        speakerPersonaCacheURL: URL = VibePersonaGenerator.speakerCacheURL
    ) -> Report? {
        let stored = defaults.integer(forKey: Config.dataMigrationVersionKey)
        guard stored < currentVersion else { return nil }
        var report = Report(fromVersion: stored, toVersion: currentVersion)

        if stored < 1 {
            // v1: Repair 512-d Metal-padded WeSpeaker embeddings, recover skipped voiceprint
            // samples, retroactively apply tuned speaker matching across saved meetings/Ambient
            // episodes, retire audio-less sessions from "hasn't been read yet", and invalidate
            // pre-v2 Vibes persona caches.
            report.repairedEmbeddingsSessions = MeetingStore.repairPaddedEmbeddings(root: meetingsRoot)
            report.backfilledVoiceprintSamples = MeetingStore.backfillVoiceprintsFromLabeledSessions(root: meetingsRoot)
            let matched = MeetingStore.retroactivelyMatchSavedSessions(
                sensitivity: sensitivity, root: meetingsRoot)
            report.retroactivelyUpdatedSessions = matched.updatedSessions
            report.newlyLabeledSpeakers = matched.newlyLabeledSpeakers
            report.newlySuggestedSpeakers = matched.newlySuggestedSpeakers
            report.retiredAudiolessSessions = MeetingStore.retireAudiolessSessionsFromMoodScan(root: meetingsRoot)

            let fm = FileManager.default
            var cleared = false
            for url in [personaCacheURL, speakerPersonaCacheURL] where fm.fileExists(atPath: url.path) {
                try? fm.removeItem(at: url)
                cleared = true
            }
            report.clearedStalePersonas = cleared
            report.shouldTriggerMoodBackfill = true
        }

        defaults.set(currentVersion, forKey: Config.dataMigrationVersionKey)
        return report
    }
}
