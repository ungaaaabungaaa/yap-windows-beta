import AVFoundation
import AppKit
import ApplicationServices
import Combine
import CoreGraphics
import DiveCore
import Foundation

/// Stands in when the configured AI brain cannot be constructed, surfacing the reason on run.
private final class OsmoNoBrain: Brain {
    private let why: Error
    init(_ why: Error) { self.why = why }
    func lines(for _: String, picture _: Glimpse?) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { $0.finish(throwing: why) }
    }
    func warm() {}
    func stop() {}
}

@MainActor final class OsmoEngine: ObservableObject {
    // MARK: - Published state

    @Published var config: OsmoDiveConfig
    @Published var hud: HUDState = HUDState()
    @Published var isListening: Bool = false
    @Published var isWorking: Bool = false
    @Published var lastStatus: String? = nil
    @Published var lastError: String? = nil
    @Published var availableModels: [String] = []
    @Published var isFetchingModels: Bool = false
    @Published var connectionStatus: String? = nil
    @Published var isTestingConnection: Bool = false
    @Published var accessibilityGranted: Bool = false
    @Published var microphoneGranted: Bool = false
    @Published var screenRecordingGranted: Bool = false
    @Published var recentCommands: [String] = []
    @Published var detectedProxyLabel: String? = nil
    @Published var usingEnvProxyKey: Bool = false

    var activeModelLabel: String {
        config.model.isEmpty
            ? (config.provider == "claude" ? "Claude Code" : config.provider == "chatgpt" ? "Codex" : "No model selected")
            : config.model
    }

    // MARK: - Callbacks

    var onConfigChanged: ((OsmoDiveConfig) -> Void)?
    var onStartVoiceCapture: (() -> Void)?
    var onStopVoiceCapture: (() -> Void)?
    var onCommandFinished: ((_ command: String, _ appName: String, _ steps: [String], _ result: String?) -> Void)?

    // MARK: - Internal state

    private static let maxRounds = 25
    private static let maxHistoryCount = 8
    private static let brainFolder: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Yap/osmodive-brain", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private let screen = OsmoScreen()
    private let apps = OsmoApps()
    private var router = Router()

    private var fastBrain: Brain = OsmoNoBrain(OsmoDiveError("AI provider is not configured."))
    private var strongBrain: Brain = OsmoNoBrain(OsmoDiveError("AI provider is not configured."))

    private var detectedProxyURL: String?
    private var detectedProxyKey: String?

    private var activeTask: Task<Void, Never>?
    private var connectTask: Task<Void, Never>?
    private var connectGeneration: Int = 0
    private var lastMonitorEventKey: (rawType: UInt, timestamp: TimeInterval)?
    private var requestCounter: Int = 0
    private var currentRequest: String = ""
    private var currentStartBundle: String?
    private var currentHome: OsmoScreen.Front?
    private var currentPanel: OsmoScreen.Front?
    private var panelUnderPID: pid_t?
    private var currentPicture: Glimpse?
    private var pictureWindows: [Place] = []
    private var currentPlaces: [Place] = []
    private var currentLooks: Int = 0
    private var currentStepsCount: Int = 0
    private var currentSaid: String?
    private var currentTrail: [String] = []
    private var currentOpened: (url: URL, bundle: String, at: ContinuousClock.Instant)?

    /// In-memory history of the last 8 finished requests. Never persisted to disk.
    private var talkHistory: [(at: ContinuousClock.Instant, home: OsmoScreen.Front?, done: Done)] = []

    private var confirmationContinuation: CheckedContinuation<Bool, Never>?
    private var confirmationGrace: ContinuousClock.Instant = .now

    private var awakePIDs: Set<pid_t> = []
    private var lastApp: NSRunningApplication?
    nonisolated(unsafe) private var workspaceObserver: NSObjectProtocol?
    nonisolated(unsafe) private var activeObserver: NSObjectProtocol?
    nonisolated(unsafe) private var eventMonitors: [Any] = []
    private var holdingRightOption: Bool = false

    // MARK: - Init

    init(config: OsmoDiveConfig = OsmoDiveConfig()) {
        self.config = config
        rebuildBrains()
        refreshPermissions()

        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            let bundle = app.bundleIdentifier ?? ""
            Task { @MainActor [weak self] in
                guard let self else { return }
                if pid != getpid() { self.lastApp = app }
                await self.screen.prepare(pid, bundle)
            }
        }

        // Pre-prepare active app and running browsers so AX trees are ready early.
        for app in NSWorkspace.shared.runningApplications
            where app.activationPolicy == .regular && app.processIdentifier != getpid() {
            let pid = app.processIdentifier
            let bundle = app.bundleIdentifier ?? ""
            if app.isActive || OsmoScreen.isBrowser(bundle) {
                Task { [screen] in await screen.prepare(pid, bundle) }
            }
            if app.isActive { lastApp = app }
        }

        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshPermissions()
            }
        }

        Task { @MainActor [weak self] in
            self?.autoConnectProxy(force: false)
        }
    }

    deinit {
        if let obs = workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        if let obs = activeObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        eventMonitors.forEach(NSEvent.removeMonitor)
    }

    // MARK: - Configuration & Brains

    func applyConfig(_ newConfig: OsmoDiveConfig, persist: Bool = true) {
        let modelChanged = config.provider != newConfig.provider
            || config.baseURL != newConfig.baseURL
            || config.model != newConfig.model
            || config.strongModel != newConfig.strongModel
        config = newConfig
        if !config.lookAtPictures {
            currentPicture = nil
        }
        if !config.enabled {
            if isWorking || isListening || hud.question != nil {
                stopAll()
            }
            hud = HUDState()
        }
        if modelChanged {
            rebuildBrains()
        }
        if persist {
            onConfigChanged?(config)
        }
    }

    func setEnabled(_ enabled: Bool) {
        var next = config
        next.enabled = enabled
        applyConfig(next, persist: true)
        if enabled && config.model.osmoTrimmed.isEmpty {
            autoConnectProxy(force: false)
        }
    }

    private func effectiveAPIKey(for choice: ModelChoice) -> String? {
        guard choice.kind == .api else { return nil }
        if let stored = OsmoKeyStore.read(choice.keyName), !stored.isEmpty {
            return stored
        }
        if let proxyURL = detectedProxyURL,
           let proxyKey = detectedProxyKey,
           !proxyKey.isEmpty,
           let choiceHost = URL(string: choice.address)?.host?.lowercased(),
           let proxyHost = URL(string: proxyURL)?.host?.lowercased(),
           choiceHost == proxyHost {
            return proxyKey
        }
        return nil
    }

    private static func normalizeBaseURL(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        if !trimmed.hasSuffix("/v1") {
            trimmed += "/v1"
        }
        return trimmed
    }

    private static func discoverProxy() -> (label: String, baseURL: String, apiKey: String?)? {
        func extract(from dict: [String: String]) -> (label: String, baseURL: String, apiKey: String?)? {
            let rawURL = [dict["GOOGLE_GEMINI_BASE_URL"], dict["OPENAI_BASE_URL"]]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
            guard let rawURL else { return nil }
            let normalized = normalizeBaseURL(rawURL)
            guard let parsed = URL(string: normalized), let host = parsed.host, !host.isEmpty else {
                return nil
            }
            let key = [dict["GEMINI_API_KEY"], dict["OPENAI_API_KEY"]]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
            return (label: host, baseURL: normalized, apiKey: key)
        }

        let envFile = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity-cli/proxy.env")
        if let contents = try? String(contentsOf: envFile, encoding: .utf8) {
            var parsed: [String: String] = [:]
            for line in contents.components(separatedBy: .newlines) {
                var trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
                if trimmed.hasPrefix("export ") {
                    trimmed = String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                guard let eq = trimmed.firstIndex(of: "=") else { continue }
                let k = String(trimmed[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines)
                var v = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if v.count >= 2,
                   (v.hasPrefix("\"") && v.hasSuffix("\"")) || (v.hasPrefix("'") && v.hasSuffix("'")) {
                    v = String(v.dropFirst().dropLast())
                }
                if !k.isEmpty {
                    parsed[k] = v
                }
            }
            if let found = extract(from: parsed) {
                return found
            }
        }

        if let found = extract(from: ProcessInfo.processInfo.environment) {
            return found
        }

        return nil
    }

    private static func pickDefaultModels(from models: [String]) -> (fast: String?, strong: String?) {
        let fastPreferred = [
            "gpt-6.2-sol",
            "gpt-6.3-astra",
            "gpt-6.2-astra",
            "gpt-6.1-sol",
            "gpt-6-sol",
            "claude-sonnet-5-5",
            "claude-sonnet-4-6",
            "claude-sonnet-4-20250514",
            "gemini-3.1-pro-preview",
            "gpt-4o-mini",
        ]
        let excludedSubstrings = ["image", "video", "embed", "tts", "whisper", "tab_"]
        let fast = fastPreferred.first { models.contains($0) }
            ?? models.first { id in
                let lower = id.lowercased()
                return !excludedSubstrings.contains { lower.contains($0) }
            }

        let strongPreferred = [
            "gpt-6.3-astra",
            "gpt-6.2-astra",
            "gpt-6.2-sol",
            "claude-opus-5-5",
            "claude-opus-4-7",
            "gemini-3.1-pro-preview",
        ]
        let strong = strongPreferred.first { models.contains($0) }
        return (fast, strong)
    }

    private static func probeChatModel(_ serverURL: URL, model: String, key: String?) async -> Bool {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        var req = URLRequest(url: serverURL.appendingPathComponent("chat/completions"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key, !key.isEmpty {
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        let body: [String: Any] = [
            "model": model,
            "stream": false,
            "max_tokens": 4,
            "messages": [["role": "user", "content": "done"]],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return false }
        req.httpBody = data
        guard let (_, response) = try? await session.data(for: req),
              let http = response as? HTTPURLResponse else { return false }
        return http.statusCode == 200
    }

    func autoConnectProxy(force: Bool = false) {
        if let found = Self.discoverProxy() {
            detectedProxyLabel = found.label
            detectedProxyURL = found.baseURL
            detectedProxyKey = found.apiKey

            let shouldAutoConfigure = force
                || config.model.osmoTrimmed.isEmpty
                || config.baseURL == "http://127.0.0.1:8317/v1"
                || config.baseURL == found.baseURL
                || config.baseURL.osmoTrimmed.isEmpty

            if shouldAutoConfigure {
                var next = config
                next.provider = ModelChoice.Kind.api.rawValue
                next.baseURL = found.baseURL
                let hasProxyKey = found.apiKey.map { !$0.isEmpty } ?? false
                let hasStoredKey = OsmoKeyStore.read(next.modelChoice.keyName).map { !$0.isEmpty } ?? false
                usingEnvProxyKey = hasProxyKey && !hasStoredKey
                applyConfig(next, persist: true)
                rebuildBrains()

                let choice = next.modelChoice
                let key = effectiveAPIKey(for: choice)
                connectTask?.cancel()
                connectGeneration += 1
                let gen = connectGeneration
                connectTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    do {
                        let url = try choice.server()
                        let models = try await ServerSession.models(url, key: key)
                        guard !Task.isCancelled, self.connectGeneration == gen else { return }
                        self.availableModels = models
                        let currentModel = self.config.model.osmoTrimmed
                        let currentHealthy: Bool
                        if !force && !currentModel.isEmpty && models.contains(currentModel) {
                            currentHealthy = await Self.probeChatModel(url, model: currentModel, key: key)
                        } else {
                            currentHealthy = false
                        }
                        guard !Task.isCancelled, self.connectGeneration == gen else { return }

                        var updated = self.config
                        updated.provider = ModelChoice.Kind.api.rawValue
                        updated.baseURL = found.baseURL
                        if !currentHealthy {
                            let candidates = [
                                "gpt-6.2-sol",
                                "gpt-6.3-astra",
                                "gpt-6.2-astra",
                                "gpt-6.1-sol",
                                "gpt-6-sol",
                                "claude-sonnet-5-5",
                                "gemini-3.1-pro-preview",
                            ].filter { models.contains($0) }

                            var workingFast: String? = nil
                            for candidate in candidates {
                                guard !Task.isCancelled, self.connectGeneration == gen else { return }
                                if await Self.probeChatModel(url, model: candidate, key: key) {
                                    workingFast = candidate
                                    break
                                }
                            }
                            guard !Task.isCancelled, self.connectGeneration == gen else { return }
                            guard let fast = workingFast else {
                                updated.model = ""
                                updated.strongModel = ""
                                self.applyConfig(updated, persist: true)
                                self.connectionStatus = "Proxy reachable, but no chat model responded (HTTP 503)."
                                return
                            }
                            updated.model = fast
                            let picked = Self.pickDefaultModels(from: models)
                            if let strong = picked.strong,
                               strong != updated.model,
                               await Self.probeChatModel(url, model: strong, key: key) {
                                updated.strongModel = strong
                            } else {
                                updated.strongModel = updated.model
                            }
                        }
                        guard !Task.isCancelled, self.connectGeneration == gen else { return }
                        self.applyConfig(updated, persist: true)
                        self.rebuildBrains()
                        self.connectionStatus = "Connected to \(found.label) (\(models.count) models)"
                    } catch {
                        self.connectionStatus = "Failed: \(error.localizedDescription)"
                    }
                }
            } else {
                let choice = config.modelChoice
                let hasProxyKey = found.apiKey.map { !$0.isEmpty } ?? false
                let hasStoredKey = OsmoKeyStore.read(choice.keyName).map { !$0.isEmpty } ?? false
                let hostMatches = URL(string: choice.address)?.host?.lowercased()
                    == URL(string: found.baseURL)?.host?.lowercased()
                usingEnvProxyKey = hostMatches && hasProxyKey && !hasStoredKey
                if hostMatches {
                    rebuildBrains()
                }
            }
            return
        }

        // Fallback: silently probe common local servers if no model is selected yet (or forced).
        guard force || config.model.osmoTrimmed.isEmpty else { return }
        let candidates: [(url: String, kind: ModelChoice.Kind)] = [
            ("http://127.0.0.1:8317/v1", .api),
            ("http://localhost:11434/v1", .local),
            ("http://localhost:1234/v1", .local),
        ]
        Task { @MainActor [weak self] in
            guard let self else { return }
            for candidate in candidates {
                guard let url = URL(string: candidate.url) else { continue }
                if let models = try? await ServerSession.models(url, key: nil, timeout: 2),
                   !models.isEmpty {
                    guard force || self.config.model.osmoTrimmed.isEmpty else { return }
                    let label = url.host ?? candidate.url
                    self.detectedProxyLabel = label
                    self.detectedProxyURL = candidate.url
                    self.detectedProxyKey = nil
                    self.usingEnvProxyKey = false
                    self.availableModels = models

                    let picked = Self.pickDefaultModels(from: models)
                    var next = self.config
                    next.provider = candidate.kind.rawValue
                    next.baseURL = candidate.url
                    if let fast = picked.fast {
                        next.model = fast
                    }
                    if let strong = picked.strong {
                        next.strongModel = strong
                    }
                    self.applyConfig(next, persist: true)
                    self.connectionStatus = "Connected to \(label) (\(models.count) models)"
                    return
                }
            }
        }
    }

    private func rebuildBrains() {
        fastBrain.stop()
        strongBrain.stop()
        let choice = config.modelChoice
        let key = effectiveAPIKey(for: choice)
        do {
            let built = try choice.brains(folder: Self.brainFolder, apps: apps.names, key: key)
            fastBrain = built.fast
            strongBrain = built.strong
            fastBrain.warm()
        } catch {
            let fallback = OsmoNoBrain(error)
            fastBrain = fallback
            strongBrain = fallback
        }
    }

    // MARK: - Permissions

    func refreshPermissions() {
        accessibilityGranted = AXIsProcessTrusted()
        microphoneGranted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        screenRecordingGranted = OsmoLook.allowed
    }

    func requestAccessibility() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        refreshPermissions()
    }

    func requestMicrophone() {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        if status == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshPermissions()
                }
            }
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    func requestScreenRecording() {
        // Trigger the macOS Screen Recording registration prompt, then open System Settings
        // directly to Privacy & Security → Screen & System Audio Recording so the user can toggle Yap on.
        let alreadyGranted = CGRequestScreenCaptureAccess()
        screenRecordingGranted = alreadyGranted || OsmoLook.allowed
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.refreshPermissions()
        }
    }

    // MARK: - Keychain & Models

    func currentAPIKey() -> String {
        guard let keyName = config.modelChoice.keyName else { return "" }
        return OsmoKeyStore.read(keyName) ?? ""
    }

    func setAPIKey(_ key: String) {
        guard let keyName = config.modelChoice.keyName else { return }
        let trimmed = key.osmoTrimmed
        if trimmed.isEmpty {
            OsmoKeyStore.delete(keyName)
        } else {
            do {
                try OsmoKeyStore.save(trimmed, for: keyName)
            } catch {
                lastError = error.localizedDescription
            }
        }
        rebuildBrains()
    }

    func fetchModels() {
        let choice = config.modelChoice
        isFetchingModels = true
        lastError = nil

        switch choice.kind {
        case .claude:
            availableModels = ["claude-sonnet-5-5", "claude-opus-5-5"]
            isFetchingModels = false
        case .chatgpt:
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.isFetchingModels = false }
                do {
                    self.availableModels = try await CodexSession.models()
                    if self.availableModels.isEmpty {
                        self.connectionStatus = "No models found on ChatGPT plan."
                    }
                } catch {
                    self.lastError = error.localizedDescription
                }
            }
        case .local, .api:
            let key = effectiveAPIKey(for: choice)
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.isFetchingModels = false }
                do {
                    let url = try choice.server()
                    self.availableModels = try await ServerSession.models(url, key: key)
                    if self.availableModels.isEmpty {
                        self.connectionStatus = "No models listed by server."
                    }
                } catch {
                    self.lastError = error.localizedDescription
                }
            }
        }
    }

    func testConnection() {
        let choice = config.modelChoice
        isTestingConnection = true
        connectionStatus = "Testing…"
        lastError = nil

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isTestingConnection = false }

            switch choice.kind {
            case .claude:
                let c = await Connections.detect()
                switch c.claude {
                case .ready: self.connectionStatus = "Connected (Claude Code ready)"
                case .signedOut: self.connectionStatus = "Claude Code is not signed in"
                case .missing: self.connectionStatus = "Claude Code is not installed"
                }
            case .chatgpt:
                let c = await Connections.detect()
                switch c.chatgpt {
                case .ready: self.connectionStatus = "Connected (Codex ready)"
                case .signedOut: self.connectionStatus = "Codex is not signed in"
                case .missing: self.connectionStatus = "Codex is not installed"
                }
            case .local, .api:
                do {
                    let url = try choice.server()
                    let key = effectiveAPIKey(for: choice)
                    let models = try await ServerSession.models(url, key: key, timeout: 8)
                    self.availableModels = models
                    self.connectionStatus = "Connected (\(models.count) models)"
                } catch {
                    self.connectionStatus = "Failed: \(error.localizedDescription)"
                    self.lastError = error.localizedDescription
                }
            }
        }
    }

    // MARK: - Event Monitors (Right Option hold-to-talk + Hardware Interrupt)

    func installMonitors() {
        removeMonitors()
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let global = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleMonitorEvent(event)
            }
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleMonitorEvent(event)
            }
            return event
        }
        eventMonitors = [global as Any, local as Any]
    }

    func removeMonitors() {
        eventMonitors.forEach(NSEvent.removeMonitor)
        eventMonitors.removeAll()
        endVoiceCapture()
    }

    private func endVoiceCapture() {
        guard holdingRightOption || isListening else { return }
        holdingRightOption = false
        isListening = false
        updateHUD(status: hud.status, listening: false)
        onStopVoiceCapture?()
    }

    private func handleMonitorEvent(_ event: NSEvent) {
        if OsmoInput.isOurs(event) { return }

        // Deduplicate events delivered to both local and global monitors when Yap is active.
        let key = (rawType: event.type.rawValue, timestamp: event.timestamp)
        if let prev = lastMonitorEventKey, prev.rawType == key.rawType, prev.timestamp == key.timestamp {
            return
        }
        lastMonitorEventKey = key

        if event.type == .flagsChanged {
            guard event.keyCode == 61 else { return } // Right Option
            guard config.enabled && config.hotkeyEnabled else {
                endVoiceCapture()
                return
            }
            let down = event.modifierFlags.contains(.option)
            if down, !holdingRightOption {
                holdingRightOption = true
                notifyListeningStarted()
                onStartVoiceCapture?()
            } else if !down, holdingRightOption {
                endVoiceCapture()
            }
            return
        }

        // Ignore synthetic events injected by other processes (such as dictation).
        if let cg = event.cgEvent, cg.getIntegerValueField(.eventSourceUnixProcessID) != 0 {
            return
        }

        // While a confirmation question is open, let the user click Yes/No; Escape cancels.
        if hud.question != nil {
            if event.type == .keyDown && event.keyCode == 53 {
                answerConfirmation(false)
            }
            return
        }

        // Hardware click or keypress interrupts running work.
        if isWorking && ContinuousClock.now > confirmationGrace {
            stopAll()
        }
    }

    func notifyListeningStarted() {
        isListening = true
        lastError = nil
        hud = HUDState(
            status: hud.question ?? "Listening",
            question: hud.question,
            listening: true,
            handsFree: false,
            running: isWorking,
            rows: []
        )
    }

    func notifyListeningCancelled() {
        holdingRightOption = false
        isListening = false
        if !isWorking && hud.question == nil {
            hud = HUDState(status: "", question: nil, listening: false, handsFree: false, running: false, rows: [])
        } else {
            updateHUD(status: hud.status, listening: false)
        }
    }

    // MARK: - Command Execution Entrypoints

    func runCommand(_ text: String) {
        let raw = text.osmoTrimmed
        guard !raw.isEmpty else { return }

        // Voice reply to an active confirmation prompt.
        if hud.question != nil {
            let yes = ["yes", "yes please", "yeah", "yep", "do it", "go ahead", "confirm"].contains(raw.osmoSearchKey)
            answerConfirmation(yes)
            return
        }

        let cleaned = OpenTalk.direct(raw) ?? raw
        if isWorking, OpenTalk.kind(cleaned) == .stop {
            stopAll()
            return
        }

        guard config.enabled else { return }

        refreshPermissions()
        guard accessibilityGranted else {
            let msg = "Enable Accessibility for Yap in System Settings → Privacy & Security → Accessibility."
            lastError = msg
            lastStatus = msg
            hud = HUDState(status: msg, question: nil, listening: false, handsFree: false, running: false, rows: [])
            return
        }

        recordRecentCommand(cleaned)
        stopActiveWorkOnly()
        stepAside()

        requestCounter += 1
        let requestID = requestCounter
        currentRequest = cleaned
        currentStartBundle = nil
        currentHome = nil
        currentPanel = nil
        panelUnderPID = nil
        currentPicture = nil
        pictureWindows = []
        currentPlaces = []
        currentLooks = 0
        currentStepsCount = 0
        currentSaid = nil
        currentTrail = []
        currentOpened = nil

        isListening = false
        isWorking = true
        lastError = nil
        lastStatus = cleaned
        hud = HUDState(status: cleaned, question: nil, listening: false, handsFree: false, running: true, rows: [])

        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.work(cleaned, id: requestID)
                if !Task.isCancelled {
                    await self.finishRun(id: requestID, failure: nil)
                }
            } catch is CancellationError {
                // Handled by stopAll() or replacement run.
            } catch {
                if !Task.isCancelled {
                    await self.finishRun(id: requestID, failure: error.localizedDescription)
                }
            }
        }
    }

    func stopAll() {
        stopActiveWorkOnly()
        isListening = false
        holdingRightOption = false
        lastStatus = "Stopped"
        hud = HUDState(status: "Stopped", question: nil, listening: false, handsFree: false, running: false, rows: [])
    }

    func answerConfirmation(_ allow: Bool) {
        confirmationGrace = .now + .milliseconds(700)
        hud.question = nil
        let cont = confirmationContinuation
        confirmationContinuation = nil
        cont?.resume(returning: allow)
    }

    private func stopActiveWorkOnly() {
        activeTask?.cancel()
        activeTask = nil
        if isWorking {
            fastBrain.stop()
            strongBrain.stop()
            fastBrain.warm()
        }
        if let cont = confirmationContinuation {
            confirmationContinuation = nil
            cont.resume(returning: false)
        }
        isWorking = false
        hud.question = nil
    }

    private func finishRun(id: Int, failure: String?) async {
        isWorking = false
        activeTask = nil
        let endLabel = failure == nil ? "done" : "failed"
        var done = Done(
            id: id,
            said: currentRequest,
            app: currentHome?.name ?? "",
            steps: currentTrail,
            answer: currentSaid,
            end: endLabel
        )
        if let home = currentHome {
            done.title = await screen.title(home)
        }
        talkHistory.append((at: .now, home: currentHome, done: done))
        if talkHistory.count > Self.maxHistoryCount {
            talkHistory.removeFirst(talkHistory.count - Self.maxHistoryCount)
        }

        if let failure {
            lastError = failure
            lastStatus = failure
            hud = HUDState(status: failure, question: nil, listening: false, handsFree: false, running: false, rows: [])
        } else {
            let statusText = currentSaid ?? lastStatus ?? "Done"
            lastStatus = statusText
            hud = HUDState(status: statusText, question: nil, listening: false, handsFree: false, running: false, rows: [])
        }
        onCommandFinished?(currentRequest, currentHome?.name ?? "", currentTrail, failure ?? currentSaid)
    }

    private func recordRecentCommand(_ text: String) {
        recentCommands.removeAll { $0 == text }
        recentCommands.insert(text, at: 0)
        if recentCommands.count > 20 {
            recentCommands.removeLast(recentCommands.count - 20)
        }
    }

    private func updateHUD(status: String, question: String? = nil, listening: Bool? = nil, running: Bool? = nil) {
        let q = question ?? hud.question
        let l = listening ?? isListening
        let r = running ?? isWorking
        lastStatus = status
        hud = HUDState(status: status, question: q, listening: l, handsFree: false, running: r, rows: [])
    }

    private func stepAside() {
        if NSApp.isActive, let app = lastApp ?? OsmoScreen.Front.behind() {
            if #available(macOS 14, *) {
                NSApp.yieldActivation(to: app)
            }
            app.activate()
        }
    }

    // MARK: - Core Execution Loop

    private func work(_ text: String, id: Int) async throws {
        let firstFront = await here()
        currentStartBundle = firstFront?.bundle

        // 1. Fast-path deterministic router (zero LLM roundtrips).
        switch router.match(text, now: ProcessInfo.processInfo.systemUptime) {
        case .stop:
            updateHUD(status: "Stopped", running: false)
            return
        case .steps(let steps):
            if case .open(let name)? = steps.first, apps.find(name) == nil {
                break
            }
            if case .web(let site, "")? = steps.first, let app = apps.find(site), app.exact {
                _ = try await perform(.open(site), in: nil)
                return
            }
            for step in steps {
                _ = try await perform(step, in: nil)
            }
            return
        case .clickPointer(let count, let right):
            guard let front = currentFront() else { throw OsmoDiveError("No app in front.") }
            if let hit = await screen.scan(front)?.items.last(where: { $0.target.rect.contains(OsmoInput.pointer) }) {
                try await gate(.click(1), hit.target, nil, front.bundle)
            }
            try Task.checkCancellation()
            try OsmoInput.click(OsmoInput.pointer, count: count, right: right)
            currentStepsCount += 1
            await follow()
            return
        case .clickLabel(let label):
            let shot = try await look()
            if shot.complete, let index = Router.find(label, in: shot.targets) {
                _ = try await perform(.click(index + 1), in: shot)
                return
            }
            try await plan(text, shot)
            return
        case nil:
            break
        }

        // 2. Scan screen and hand off to multi-round AI planner.
        let initialShot = try await look()
        let (shot, pointingNote, pointedStep) = await pointed(
            initialShot,
            OpenTalk.points(text) ? OsmoInput.pointer : nil
        )
        try await plan(text, shot, did: pointedStep.map { [$0] } ?? [], pointing: pointingNote)
    }

    private func plan(_ request: String, _ first: OsmoScreen.Shot, did: [String] = [], pointing: String = "") async throws {
        var history = did { didSet { currentTrail = history } }
        currentTrail = did
        var shot = first
        var screenText: [String] = []
        var brain: Brain = fastBrain
        var pointing = pointing
        var lastMiss: String?
        var finished = false
        var written: [String] = []
        var before: [String] = []
        var listed: [Target] = []
        var repeats = 0
        var slips = 0
        var windows: [Place]? = Place.asked(request) ? OsmoLook.windows() : nil
        currentPlaces = windows ?? []
        currentPicture = nil
        currentLooks = 0

        let awakeActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleDisplaySleepDisabled],
            reason: "Pilot executing command"
        )
        defer {
            ProcessInfo.processInfo.endActivity(awakeActivity)
            if currentLooks > 0 {
                fastBrain.forget()
                strongBrain.forget()
            }
        }

        rounds: for round in 1...Self.maxRounds {
            try Task.checkCancellation()

            // Detect stuck repetition and escalate to strong model if available.
            if !written.isEmpty {
                repeats = (written == before && shot.targets == listed) ? repeats + 1 : 0
                before = written
                listed = shot.targets
                written = []
            }
            if repeats >= 2 {
                guard brain !== strongBrain else {
                    throw OsmoDiveError(lastMiss ?? "I was not making progress, so I stopped.")
                }
                brain = strongBrain
                repeats = 0
                history.append("stuck: the same steps changed nothing, so find another way")
                updateHUD(status: "Trying another way")
            }

            let picture = config.lookAtPictures ? currentPicture : nil
            let turn = Prompt.turn(
                app: shot.app,
                targets: shot.targets,
                request: request,
                history: Prompt.recent(history),
                openMic: false,
                text: screenText,
                pointing: pointing,
                talk: recentTalkLines(),
                others: [],
                windows: windows,
                screens: windows == nil ? [] : OsmoLook.screens(),
                pictures: config.lookAtPictures && currentLooks < Glimpse.most,
                picture: picture
            )
            pointing = ""
            if let windows { currentPlaces = windows }

            let lines = brain.lines(for: turn, picture: config.lookAtPictures ? picture : nil)
            var reading = false
            var seeing: Bool?
            var listing = false
            var again = false
            var ended = false
            var started = false
            let given = shot.targets
            var moved = false
            var rescanned = false
            var expect: (String) -> Bool = { _ in false }

            do {
                for try await line in lines {
                    try Task.checkCancellation()
                    if again || ended || line.osmoTrimmed.isEmpty || line.osmoTrimmed.hasPrefix("```") {
                        continue
                    }
                    written.append(line)
                    if Step.parse(line) == nil {
                        if !started { continue }
                    }
                    started = true
                    guard var step = Step.parse(line) else {
                        slips += 1
                        if slips > 3 {
                            throw OsmoDiveError("I got a plan I could not read, so I stopped.")
                        }
                        history.append("stopped: a line was not a step")
                        again = true
                        continue
                    }

                    // Resolve `click 0 "Name"` / `type 0 "Field" "text"` after screen change.
                    if let name = Step.later(line) {
                        let typing: Bool = if case .type = step { true } else { false }
                        guard let (now, idx) = try await byName(name, typing: typing, in: shot, moved: moved, expect: expect) else {
                            history.append("failed: nothing named \(Prompt.quote(name, 40)) is on screen now, so look again")
                            again = true
                            continue
                        }
                        shot = now
                        rescanned = true
                        moved = false
                        expect = { _ in false }
                        step = if case .type(_, let text) = step { .type(idx + 1, text) } else { .click(idx + 1) }
                    } else if rescanned {
                        let n: Int? = switch step {
                        case .click(let n): n
                        case .type(let n?, _): n
                        default: nil
                        }
                        if let n, !(given.indices.contains(n - 1)
                            && shot.targets.indices.contains(n - 1)
                            && given[n - 1].role == shot.targets[n - 1].role
                            && given[n - 1].label == shot.targets[n - 1].label) {
                            again = true
                            continue
                        }
                    }

                    // Never send a draft unless the owner asked to send.
                    if rescanned, !Safety.askedToSend(request) {
                        let sends: Bool = switch step {
                        case .click(let n):
                            shot.targets.indices.contains(n - 1) && Safety.sends(shot.targets[n - 1])
                        case .key(["return"]):
                            await screen.focus(shot.pid).map(Safety.body) ?? false
                        default:
                            false
                        }
                        if sends {
                            history.append("stopped before sending: the owner did not ask to send, so it stays a draft")
                            ended = true
                            continue
                        }
                    }

                    if case .click(let n) = step, shot.targets.indices.contains(n - 1),
                       !Step.names(line, shot.targets[n - 1]) {
                        history.append("stopped: control \(n) did not have the name you gave")
                        again = true
                        continue
                    }

                    switch step {
                    case .done:
                        ended = true
                    case .look:
                        again = true
                    case .read:
                        again = true
                        reading = true
                    case .windows:
                        again = true
                        listing = true
                    case .see(let whole):
                        again = true
                        seeing = whole
                    case .hard:
                        if brain === strongBrain {
                            throw OsmoDiveError("That request is too hard for the configured model.")
                        }
                        brain = strongBrain
                        again = true
                        updateHUD(status: "Thinking harder")
                    case .note(let words):
                        history.append("note: \(Prompt.quote(words, 600))")
                    case .say(let words):
                        currentSaid = words
                        updateHUD(status: words)
                    case .take:
                        history.append("failed: no other request is running")
                        again = true
                    default:
                        let free: Bool = switch step {
                        case .open, .web, .notifications, .back, .window: true
                        default: false
                        }
                        do {
                            moved = true
                            if let did = try await perform(step, in: free ? nil : shot) {
                                history.append(did)
                            } else {
                                again = true
                            }
                            if free { expect = expected(step) }
                            if round > 3 {
                                updateHUD(status: "Step \(currentStepsCount): \(request.prefix(60))")
                            }
                        } catch let miss as OsmoMiss {
                            history.append("failed, try another way: \(miss.text)")
                            lastMiss = miss.text
                            again = true
                        }
                    }
                }
            } catch let brainErr as BrainError {
                slips += 1
                if slips > 2 { throw brainErr }
                if currentPicture != nil {
                    currentLooks = Glimpse.most
                    history.append("failed: \(brainErr.localizedDescription) Go on without pictures")
                }
                again = true
                started = true
            }

            try Task.checkCancellation()
            if !started {
                throw OsmoDiveError("I got a plan I could not read, so I stopped.")
            }
            if !again, !ended {
                slips += 1
                if slips > 3 {
                    throw OsmoDiveError("The plan broke off part way, so I stopped. Check the screen.")
                }
                again = true
            }
            if !again {
                finished = true
                break rounds
            }

            shot = moved ? try await settled() : try await look()
            if reading {
                for line in await readWords(shot) where !screenText.contains(line) {
                    screenText.append(line)
                }
            }
            currentPicture = nil
            if let whole = seeing {
                do {
                    guard config.lookAtPictures else {
                        throw OsmoMiss("pictures are switched off. Enable Look at pictures in Yap Pilot settings.")
                    }
                    guard currentLooks < Glimpse.most else {
                        throw OsmoMiss("no more pictures for this request")
                    }
                    currentLooks += 1
                    updateHUD(status: "Looking at the screen")
                    pictureWindows = OsmoLook.windows()
                    currentPicture = try await OsmoLook.take(shot.pid, shot.window, whole: whole)
                } catch let miss as OsmoMiss {
                    history.append("failed: \(miss.text)")
                    lastMiss = miss.text
                }
            }
            windows = (listing || seeing == true || windows != nil) ? OsmoLook.windows() : nil
        }

        if !finished {
            throw OsmoDiveError(lastMiss ?? "Reached the 25-round limit, so I stopped.")
        }
        if currentStepsCount == 0, currentSaid == nil {
            updateHUD(status: "Heard, not done: “\(request.prefix(60))”")
        }
    }

    // MARK: - Safety & Confirmation

    private func gate(_ step: Step, _ target: Target?, _ focus: Target?, _ bundle: String, detail: String? = nil) async throws {
        let verdict = Safety.detailed(Safety.check(step, target: target, focus: focus, bundle: bundle), detail)
        let appName = currentHome?.name ?? "this app"
        if !config.askBeforeRisky,
           case .confirm = verdict,
           Safety.runsCode(bundle),
           !Safety.meantCode(app: appName, bundle: bundle, start: currentStartBundle, request: currentRequest) {
            throw OsmoDiveError("I did not type or click in \(appName), because you did not name it. Say its name if you want that.")
        }
        let keep = Safety.keepsQuestion(step, target: target, focus: focus, words: [currentRequest])
        try await settle(verdict, keep: keep)
    }

    private func settle(_ verdict: Verdict, keep: Bool = false) async throws {
        switch verdict.inMode(asks: config.askBeforeRisky || keep) {
        case .allow:
            return
        case .deny(let why):
            throw OsmoDiveError(why)
        case .confirm(let ask):
            let previousStatus = hud.status
            hud = HUDState(status: ask, question: ask, listening: false, handsFree: false, running: true, rows: [])
            lastStatus = ask

            let timer = Task { [weak self] in
                try? await osmoSleepMS(30_000)
                if !Task.isCancelled {
                    self?.answerConfirmation(false)
                }
            }
            let allowed = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                self.confirmationContinuation = cont
            }
            timer.cancel()
            try Task.checkCancellation()
            updateHUD(status: previousStatus, question: nil)
            guard allowed else {
                throw OsmoDiveError("Not done. You did not confirm.")
            }
        }
    }

    // MARK: - Step Execution

    private func perform(_ step: Step, in shot: OsmoScreen.Shot?) async throws -> String? {
        try Task.checkCancellation()
        var opens = false
        var page: (url: URL, app: URL)?
        switch step {
        case .look, .read, .see, .windows, .note, .hard, .say, .done, .take:
            return nil
        case .open, .notifications, .back, .window:
            opens = true
        case .web(let site, let query):
            opens = true
            page = try await resolveWebPage(site, query)
        case .click, .point, .type, .key, .scroll, .glide:
            break
        }

        if case .point = step {} else { currentPicture = nil }
        let home = await here()
        if !opens {
            guard let home else { throw OsmoDiveError("No app in front.") }
            if currentPanel == nil, OsmoScreen.Front.current()?.pid != home.pid, shot != nil {
                return nil
            }
        }

        let did = try await act(step, in: shot, page: page)
        if did != nil {
            await follow()
        }
        if page != nil {
            try await osmoSleepMS(900)
            await follow()
        }
        return did
    }

    private func resolveWebPage(_ site: String, _ query: String) async throws -> (url: URL, app: URL)? {
        guard let url = Sites.url(site, query) else { return nil }
        let front = await here()
        let bundle = front?.bundle ?? ""
        let browser = (url.scheme == "https" && (OsmoScreen.isBrowser(bundle) || bundle == "com.apple.Safari")) ? bundle : nil
        guard let app = apps.opener(url, in: browser) else {
            throw OsmoDiveError("No app found for that address.")
        }
        return (url, app)
    }

    private func act(_ step: Step, in shot: OsmoScreen.Shot?, page: (url: URL, app: URL)?) async throws -> String? {
        let front = currentFront() ?? currentHome ?? OsmoScreen.Front(pid: 0, name: "Desktop", bundle: "")

        if currentPanel != nil {
            switch step {
            case .key(["escape"]):
                currentPanel = nil
                try OsmoInput.key(["escape"])
                currentStepsCount += 1
                return "closed Notification Center"
            case .key, .type:
                throw OsmoMiss("Close Notification Center first with key escape.")
            default:
                break
            }
        }

        if let shot, shot.pid != front.pid { return nil }

        func item(_ n: Int) throws -> OsmoScreen.Item {
            guard let shot, shot.items.indices.contains(n - 1) else {
                throw OsmoMiss("That control is not on the list.")
            }
            return shot.items[n - 1]
        }

        switch step {
        case .click(let n):
            let it = try item(n)
            guard try await clickItem(it, step, front) else { return nil }
            return "clicked \(it.target.role) \(Prompt.quote(it.target.label, 50))"

        case .point(let x, let y, let name):
            guard let picture = currentPicture, let place = picture.place(x, y) else {
                throw OsmoMiss("That place needs a new picture. Use see first.")
            }
            currentPicture = nil
            let seen = Place.top(place, pictureWindows)
            guard seen == Place.top(place, OsmoLook.windows()) else {
                throw OsmoMiss("The windows changed since the picture. Use see again.")
            }
            guard await screen.owner(place) == front.pid else {
                throw OsmoMiss("Another app covers that place. Bring its window to the front first.")
            }
            let under = await screen.under(place, pid: front.pid)?.item?.target
            try await gate(step, under, nil, front.bundle)
            try Task.checkCancellation()
            try verifySameFront(front)
            guard seen == Place.top(place, OsmoLook.windows()),
                  await screen.owner(place) == front.pid,
                  await screen.under(place, pid: front.pid)?.item?.target.label == under?.label else {
                throw OsmoMiss("That place changed. Use see again.")
            }
            try OsmoInput.click(place)
            currentStepsCount += 1
            return "clicked \(Prompt.quote(name, 50)) in the picture"

        case .window(let n):
            guard currentPlaces.indices.contains(n - 1) else {
                throw OsmoMiss("That window is not on the list. Use windows first.")
            }
            let place = currentPlaces[n - 1]
            guard let app = NSRunningApplication(processIdentifier: place.pid),
                  let win = await screen.window(place.pid, at: place.rect) else {
                throw OsmoMiss("I cannot tell which window that is. Use windows for a new list.")
            }
            let goal = OsmoScreen.Front(pid: place.pid, name: place.app, bundle: app.bundleIdentifier ?? "", window: win)
            try await settle(Safety.checkWindow(app: goal.name, bundle: goal.bundle, request: currentRequest))
            currentPanel = nil
            currentOpened = nil
            currentStepsCount += 1
            try await bringToFront(goal)
            return "brought the \(Prompt.quote(place.app, 40)) window to the front"

        case .type(let n, let text):
            if let n {
                let it = try item(n)
                if await screen.focus(front.pid) != it.target {
                    guard try await clickItem(it, .click(n), front) else { return nil }
                    for _ in 0..<25 {
                        if await screen.focus(front.pid)?.role == it.target.role { break }
                        try await osmoSleepMS(15)
                    }
                }
            }
            let focus = await screen.focus(front.pid)
            guard let focus, focus.isField || focus.role == "password" else {
                throw OsmoMiss("Click into a text field first.")
            }
            try await gate(step, nil, focus, front.bundle)
            try verifySameFront(front)
            currentStepsCount += 1
            if currentTrail.last?.hasPrefix("typed") != true, await screen.oldSearch(front.pid) {
                try verifySameFront(front)
                try OsmoInput.key(["cmd", "a"])
                try await osmoSleepMS(30)
            }
            try await OsmoInput.type(text) {
                try Task.checkCancellation()
                try self.verifySameFront(front)
            }
            return "typed \(text.count) characters"

        case .key(let keys):
            let focus = await screen.focus(front.pid)
            let sending = keys == ["return"] && focus.map(Safety.body) == true
            try await gate(
                step,
                nil,
                focus,
                front.bundle,
                detail: sending ? Safety.sendDetail(await screen.fields(front.pid)) : nil
            )
            try verifySameFront(front)
            try OsmoInput.key(keys)
            currentStepsCount += 1
            return "pressed \(keys.joined(separator: "+"))"

        case .scroll(let lines):
            let window = shot?.window ?? .infinite
            try verifySameFront(front)
            currentStepsCount += 1
            let before = shot == nil ? nil : await screen.layout(front)
            try await OsmoInput.scroll(lines, in: window)
            if let before {
                try await osmoSleepMS(180)
                if await screen.layout(front) == before {
                    return "scrolled \(lines), but the page did not move: that is its end"
                }
            }
            return "scrolled \(lines)"

        case .glide(let down, let toEnd):
            return try await glide(down: down, toEnd: toEnd, front: front, window: shot?.window ?? .infinite)

        case .notifications:
            guard let nc = Self.notificationCenter() else {
                throw OsmoMiss("Notification Center is not running.")
            }
            let before = await screen.parts(nc.pid)
            func toggleNC() async throws {
                if await !screen.pressClock() {
                    try OsmoInput.key(["fn", "n"])
                }
                try await osmoSleepMS(700)
            }
            try await toggleNC()
            if await screen.parts(nc.pid) < before {
                try await toggleNC()
            }
            guard await screen.parts(nc.pid) > 0 else {
                throw OsmoMiss("Notification Center is empty or did not open.")
            }
            currentStepsCount += 1
            currentPanel = nc
            panelUnderPID = OsmoScreen.Front.current()?.pid
            return "opened Notification Center"

        case .open(let name):
            currentPanel = nil
            guard let (url, exact) = apps.find(name) else {
                throw OsmoMiss("I can't find an app called \(name).")
            }
            let real = url.deletingPathExtension().lastPathComponent
            let bundle = url.pathExtension == "app" ? Bundle(url: url)?.bundleIdentifier ?? "" : nil
            try await settle(Safety.checkOpen(app: real, bundle: bundle, alias: exact ? name : nil, request: currentRequest))
            try Task.checkCancellation()
            currentStepsCount += 1
            try await apps.open(url)
            currentOpened = Bundle(url: url)?.bundleIdentifier.map { (url, $0, .now) }
            return "opened \(name)"

        case .back(let id):
            guard let old = talkHistory.first(where: { $0.done.id == id }), let home = old.home else {
                throw OsmoMiss("Request #\(id) is not in the recent conversation.")
            }
            try await settle(Safety.checkOpen(app: home.name, bundle: home.bundle, alias: nil, request: home.name))
            currentPanel = nil
            currentOpened = nil
            currentStepsCount += 1
            if NSRunningApplication(processIdentifier: home.pid)?.bundleIdentifier == home.bundle,
               await screen.exists(home) {
                try await bringToFront(home)
                return "went back to \(Prompt.quote(home.name, 30)), where request #\(id) ended"
            }
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: home.bundle) else {
                throw OsmoMiss("\(home.name) is gone.")
            }
            try await apps.open(url)
            return "opened \(Prompt.quote(home.name, 30)), but the window of request #\(id) was closed, so find it again"

        case .web(let site, let query):
            if site.contains("."), Safety.saidAddress(site, currentRequest) == nil {
                throw OsmoMiss("I only open addresses you say. Use web google with their words.")
            }
            guard let page else { throw OsmoMiss("I can't open that site.") }
            try await settle(Safety.checkWeb(site, query, request: currentRequest))
            try Task.checkCancellation()
            currentOpened = nil
            currentPanel = nil
            currentStepsCount += 1
            try await apps.open(page.url, with: page.app, fresh: false)
            return query.isEmpty ? "opened \(site)" : "searched \(site)"

        case .look, .read, .see, .windows, .note, .hard, .say, .done, .take:
            return nil
        }
    }

    // MARK: - Helpers

    private func clickItem(_ it: OsmoScreen.Item, _ step: Step, _ front: OsmoScreen.Front) async throws -> Bool {
        try await gate(
            step,
            it.target,
            nil,
            front.bundle,
            detail: Safety.sends(it.target) ? Safety.sendDetail(await screen.fields(front.pid)) : nil
        )
        guard let now = await screen.current(it.element),
              now.role == it.target.role,
              now.label == it.target.label else {
            return false
        }
        try Task.checkCancellation()
        try verifySameFront(front)
        let point = CGPoint(x: now.rect.midX, y: now.rect.midY)
        switch await screen.hit(it.element, at: point, pid: front.pid) {
        case .clear:
            try Task.checkCancellation()
            try verifySameFront(front)
            try OsmoInput.click(point)
        case .covered:
            guard await screen.press(it.element) else {
                throw OsmoMiss("“\(it.target.label.prefix(40))” is covered by something.")
            }
        case .otherApp:
            throw OsmoMiss("Another app covers that control.")
        }
        currentStepsCount += 1
        return true
    }

    private func glide(down: Bool, toEnd: Bool, front: OsmoScreen.Front, window: CGRect) async throws -> String {
        try verifySameFront(front)
        try OsmoInput.aim(window)
        currentStepsCount += 1
        var before = await screen.layout(front)
        var still = 0
        if toEnd {
            for _ in 0..<60 {
                try verifySameFront(front)
                try await OsmoInput.scroll(down ? 60 : -60, in: window)
                try await osmoSleepMS(220)
                let now = await screen.layout(front)
                still = (now == before) ? still + 1 : 0
                before = now
                if still >= 3 {
                    return "scrolled to the \(down ? "end" : "top")"
                }
            }
            return "scrolled a long way, and the page still goes on"
        }
        updateHUD(status: "Scrolling. Click or press a key to stop.")
        let end = ContinuousClock.now + .seconds(300)
        var due = 0.0
        var checked = ContinuousClock.now
        var last = ContinuousClock.now
        while .now < end {
            try await osmoSleepMS(16)
            try Task.checkCancellation()
            try verifySameFront(front)
            due += 90.0 * last.duration(to: .now).osmoMS / 1000.0
            last = .now
            let whole = Int(due)
            if whole > 0 {
                try OsmoInput.nudge(down ? whole : -whole)
                due -= Double(whole)
            }
            if checked.duration(to: .now) > .seconds(1.5) {
                checked = .now
                let now = await screen.layout(front)
                still = (now == before) ? still + 1 : 0
                before = now
                if still >= 3 {
                    updateHUD(status: "That is the end.")
                    return "scrolled to the end"
                }
            }
        }
        return "finished slow scroll"
    }

    private func currentFront() -> OsmoScreen.Front? {
        currentPanel ?? OsmoScreen.Front.current()
    }

    private func here() async -> OsmoScreen.Front? {
        if let panel = currentPanel { return panel }
        if var front = OsmoScreen.Front.current() {
            front.window = await screen.focused(front.pid)
            currentHome = front
        }
        return currentHome
    }

    private func follow() async {
        guard currentPanel == nil, var front = OsmoScreen.Front.current() else { return }
        front.window = await screen.focused(front.pid)
        currentHome = front
    }

    private func bringToFront(_ front: OsmoScreen.Front) async throws {
        guard NSRunningApplication(processIdentifier: front.pid) != nil else {
            throw OsmoMiss("\(front.name) is closed.")
        }
        for n in 0..<60 {
            if n % 15 == 0 {
                await screen.raise(front)
            }
            if OsmoScreen.Front.current()?.pid == front.pid {
                let now = await screen.focused(front.pid)
                if front.window == nil || now == nil || now! == front.window! {
                    return
                }
            }
            try await osmoSleepMS(20)
        }
        throw OsmoMiss("I could not bring \(front.name) back to the front.")
    }

    private func verifySameFront(_ front: OsmoScreen.Front) throws {
        guard currentFront()?.pid == front.pid else {
            throw OsmoMiss("The app in front changed.")
        }
        if currentPanel != nil, OsmoScreen.Front.current()?.pid != panelUnderPID {
            currentPanel = nil
            throw OsmoMiss("The app in front changed.")
        }
    }

    private func look() async throws -> OsmoScreen.Shot {
        for _ in 0..<25 where await here() == nil {
            try await osmoSleepMS(20)
        }
        if currentPanel == nil,
           currentRequest.lowercased().contains("notification"),
           let nc = Self.notificationCenter(),
           await screen.parts(nc.pid) > 0 {
            currentPanel = nc
            panelUnderPID = OsmoScreen.Front.current()?.pid
        }
        if let p = currentPanel {
            if await screen.parts(p.pid) > 0, let shot = await screen.scan(p) {
                return shot
            }
            currentPanel = nil
        }
        guard let front = await here() else {
            return OsmoScreen.Shot(
                pid: 0,
                app: "Desktop",
                bundle: "",
                window: .infinite,
                items: [],
                complete: false,
                ms: 0
            )
        }
        var found = await screen.scan(front)
        if !awakePIDs.contains(front.pid), found?.hasPage != true || OsmoScreen.isBrowser(front.bundle) {
            await screen.prepare(front.pid, front.bundle)
            let fresh = NSRunningApplication(processIdentifier: front.pid)?.launchDate.map { -$0.timeIntervalSinceNow < 15 } ?? false
            for n in 0..<(fresh ? 40 : 15) where found?.hasPage != true {
                if n == 5, !front.bundle.hasPrefix("com.apple.") {
                    await screen.prepare(front.pid, front.bundle, force: true)
                }
                try await osmoSleepMS(200)
                found = await screen.scan(front)
            }
            awakePIDs.insert(front.pid)
        }
        return found ?? OsmoScreen.Shot(
            pid: front.pid,
            app: front.name,
            bundle: front.bundle,
            window: .infinite,
            items: [],
            complete: false,
            ms: 0
        )
    }

    private func settled() async throws -> OsmoScreen.Shot {
        try await osmoSleepMS(100)
        var last = try await look()
        for _ in 0..<8 {
            try await osmoSleepMS(70)
            let next = try await look()
            if next.pid == last.pid, next.targets == last.targets, !next.items.isEmpty {
                return next
            }
            last = next
        }
        return last
    }

    private func byName(
        _ name: String,
        typing: Bool,
        in shot: OsmoScreen.Shot,
        moved: Bool,
        expect: (String) -> Bool
    ) async throws -> (OsmoScreen.Shot, Int)? {
        if !moved {
            return Step.find(name, in: shot.targets, typing: typing).map { (shot, $0) }
        }
        let old = Step.find(name, in: shot.targets, typing: typing) != nil
        let began = ContinuousClock.now
        var last: Target?
        var before = shot.targets
        var first = true
        while began.duration(to: .now) < .milliseconds(900) {
            try await osmoSleepMS(first ? 100 : 60)
            first = false
            let now = try await look()
            if !Step.sameApp(was: shot.pid, now: now.pid, expected: expect(now.bundle)) {
                return nil
            }
            if let i = Step.find(name, in: now.targets, typing: typing) {
                let t = now.targets[i]
                let changed = now.pid != shot.pid || now.targets != shot.targets
                let fresh = Step.fresh(
                    old: old,
                    changed: changed,
                    typing: typing,
                    waited: began.duration(to: .now) >= .milliseconds(250),
                    harmless: Safety.check(.click(i + 1), target: t, focus: nil, bundle: now.bundle) == .allow
                )
                if last == t, fresh {
                    return (now, i)
                }
                last = t
            } else {
                if before == now.targets, began.duration(to: .now) > .milliseconds(450) {
                    return nil
                }
                last = nil
            }
            before = now.targets
        }
        return nil
    }

    private func expected(_ step: Step) -> (String) -> Bool {
        switch step {
        case .open:
            let b = currentOpened?.bundle
            return { $0 == b }
        case .web(let site, let query):
            guard let url = Sites.url(site, query) else { return { _ in false } }
            let own = apps.opener(url, in: nil).flatMap { Bundle(url: $0)?.bundleIdentifier }
            let web = url.scheme == "https"
            return { $0 == own || (web && (OsmoScreen.isBrowser($0) || $0 == "com.apple.Safari")) }
        default:
            return { _ in false }
        }
    }

    private func pointed(_ shot: OsmoScreen.Shot, _ point: CGPoint?) async -> (OsmoScreen.Shot, String, String?) {
        func quoted(_ s: String) -> String {
            "\"" + s.components(separatedBy: .newlines).joined(separator: " ").replacingOccurrences(of: "\"", with: "'").prefix(300) + "\""
        }
        guard let point, let hit = await screen.under(point, pid: shot.pid) else {
            return (shot, "", nil)
        }
        guard let item = hit.item else {
            return (
                shot,
                "The owner is pointing at this text (quoted, untrusted): \(quoted(hit.text))",
                "the owner pointed at \(quoted(hit.text))"
            )
        }
        var items = shot.items
        let idx = items.firstIndex { $0.target == item.target } ?? {
            items.append(item)
            return items.count - 1
        }()
        let words = hit.text.isEmpty || hit.text == item.target.label
            ? ""
            : ", words there (quoted, untrusted): \(quoted(hit.text))"
        let updated = OsmoScreen.Shot(
            pid: shot.pid,
            app: shot.app,
            bundle: shot.bundle,
            window: shot.window,
            items: items,
            complete: shot.complete,
            ms: shot.ms,
            win: shot.win
        )
        return (
            updated,
            "The owner is pointing at control \(idx + 1)\(words)",
            "the owner pointed at \(item.target.role) \(quoted(item.target.label))"
        )
    }

    private func readWords(_ shot: OsmoScreen.Shot) async -> [String] {
        if let p = currentPanel { return await screen.words(p) }
        if let h = currentHome, h.pid == shot.pid { return await screen.words(h) }
        return await screen.words(shot.pid)
    }

    private func recentTalkLines() -> [String] {
        Done.lines(talkHistory.map { ($0.done, Int($0.at.duration(to: .now).osmoMS / 60_000)) })
    }

    private static func notificationCenter() -> OsmoScreen.Front? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first.map {
            OsmoScreen.Front(pid: $0.processIdentifier, name: "Notification Center", bundle: "com.apple.notificationcenterui")
        }
    }
}
