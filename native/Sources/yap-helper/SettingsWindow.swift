import AppKit
import Combine
import SwiftUI

/// Which side of the meeting companion rail is showing.
enum CompanionRailTab: String, Sendable {
    case agent
    case notes
}

/// Pure animation & occlusion gating logic for main-window views.
/// Ensures zero `TimelineView` / `.repeatForever` CPU ticks when a tab is hidden,
/// the window is occluded behind other apps or miniaturized, or Reduce Motion is enabled.
enum WindowAnimationGate {
    /// Returns true only when continuous animations or periodic `TimelineView`s should actively run.
    static func shouldAnimate(
        isActiveTab: Bool,
        isWindowOnScreen: Bool,
        isWindowKey: Bool,
        reduceMotion: Bool = false,
        requiresKeyWindow: Bool = true
    ) -> Bool {
        guard isActiveTab, isWindowOnScreen, !reduceMotion else { return false }
        return requiresKeyWindow ? isWindowKey : true
    }

    /// Maps AppKit window visibility flags into `(isOnScreen, isKey)`.
    static func windowState(
        isVisible: Bool,
        isMiniaturized: Bool,
        isOccluded: Bool,
        isKeyWindow: Bool
    ) -> (isOnScreen: Bool, isKey: Bool) {
        let onScreen = isVisible && !isMiniaturized && !isOccluded
        return (onScreen, onScreen && isKeyWindow)
    }
}

private struct YapWindowOnScreenKey: EnvironmentKey {
    static let defaultValue: Bool = true
}

private struct YapActiveTabKey: EnvironmentKey {
    static let defaultValue: Bool = true
}

extension EnvironmentValues {
    /// False while the main Yap window is occluded behind other windows, miniaturized, or closed.
    var yapWindowOnScreen: Bool {
        get { self[YapWindowOnScreenKey.self] }
        set { self[YapWindowOnScreenKey.self] = newValue }
    }

    /// False while a tab lives hidden inside `IsolatedTabContainer`.
    var yapIsActiveTab: Bool {
        get { self[YapActiveTabKey.self] }
        set { self[YapActiveTabKey.self] = newValue }
    }
}

/// Hands model-download progress from a background task back to the store on the main queue.
final class EnhancementModelStateSink: @unchecked Sendable {
    private weak var store: AppStore?

    init(store: AppStore) { self.store = store }

    func post(_ model: MeetingEnhancementModel, _ state: MeetingEnhancementModelState, onlyWhileDownloading: Bool = false) {
        DispatchQueue.main.async { [weak self] in
            guard let store = self?.store else { return }
            if onlyWhileDownloading && !store.enhancementModelState(model).isDownloading { return }
            store.enhancementModels[model] = state
        }
    }
}

/// Observable bridge between `AppDelegate` and the native macOS window.
/// Used exclusively on the main thread, matching `AppDelegate` and `HUDModel`.
final class AppStore: ObservableObject {
    enum Tab: String, CaseIterable, Identifiable {
        case home = "Home"
        case vibes = "Vibes"
        case history = "History"
        case settings = "Settings"
        /// Rendered as its own end-of-row tab with the on/off switch embedded (see `AmbientHeaderTab`).
        case ambient = "Ambient"

        var id: String { rawValue }

        /// Tabs drawn by the segmented `TabSwitcher`; `.ambient` sits after it.
        static let primary: [Tab] = [.home, .vibes, .history, .settings]

        var showsNearbyAmbientRail: Bool { self == .home || self == .ambient }
    }

    enum SettingsCategory: String, CaseIterable, Identifiable {
        case shortcuts
        case models
        case dictation
        case vocabulary
        case meetings
        case ambient
        case vibes
        case ai
        case osmodive
        case resources
        case general

        var id: String { rawValue }

        var title: String {
            switch self {
            case .shortcuts: return "Shortcuts"
            case .models: return "Models"
            case .dictation: return "Dictation"
            case .vocabulary: return "Vocabulary"
            case .meetings: return "Meetings"
            case .ambient: return "Ambient"
            case .vibes: return "Vibes"
            case .ai: return "Agents"
            case .osmodive: return "Pilot"
            case .resources: return "Resources"
            case .general: return "General"
            }
        }

        var symbol: String {
            switch self {
            case .shortcuts: return "keyboard"
            case .models: return "gauge.with.dots.needle.67percent"
            case .dictation: return "text.cursor"
            case .vocabulary: return "character.book.closed"
            case .meetings: return "person.2.wave.2"
            case .ambient: return "waveform.badge.mic"
            case .vibes: return "waveform.path.ecg"
            case .ai: return "sparkles"
            case .osmodive: return "cursorarrow.rays"
            case .resources: return "chart.xyaxis.line"
            case .general: return "gearshape"
            }
        }

        static func forAnchor(_ anchor: String) -> SettingsCategory? {
            switch anchor {
            case "hotkey": return .shortcuts
            case "storage", "model", "localllm", "tts", "imggen": return .models
            case "meetings", "nearby": return .meetings
            case "ambient": return .ambient
            case "vibes", "vibesLayout", "vibesMood": return .vibes
            case "ai", "skills", "agents": return .ai
            case "osmodive", "pilot", "dive", "computer-control": return .osmodive
            case "resources", "usage", "performance", "telemetry": return .resources
            case "dictation", "text", "autosend": return .dictation
            case "vocabulary", "replacements", "snippets", "learned": return .vocabulary
            case "updates", "general", "feedback", "app", "home", "homeHeader", "iphone", "phonesync": return .general
            default: return nil
            }
        }
    }

    /// Dedicated tab-selection observable so switching tabs invalidates only window chrome and
    /// `IsolatedTabContainer`, never the SwiftUI view graphs of all 5 mounted tabs.
    final class TabSelectionModel: ObservableObject {
        @Published var selectedTab: Tab = .home
    }

    /// Dedicated Settings-category/anchor observable so navigating Settings never invalidates
    /// Home, Vibes, History, Ambient, or window chrome.
    final class SettingsNavigationModel: ObservableObject {
        @Published var selectedCategory: SettingsCategory = .shortcuts
        @Published var focusUpdatesPending = false
        @Published var focusSettingsAnchor: String? = nil
    }

    /// Dedicated cover-backdrop observable so async backdrop loads only invalidate backdrop overlays
    /// and the Home cover trigger, never all 5 mounted tabs.
    final class CoverBackdropModel: ObservableObject {
        @Published var homeCoverBackdrop: WindowCoverBackdrop? = nil
        @Published var ambientCoverBackdrop: WindowCoverBackdrop? = nil
        @Published var vibesCoverBackdrop: WindowCoverBackdrop? = nil
        @Published var meetingDetailCoverId: String? = nil
        @Published var meetingDetailCoverBackdrop: WindowCoverBackdrop? = nil
        @Published var meetingDetailGeneratingCoverId: String? = nil
    }

    /// Dedicated Ambient jump-target observable so opening a conversation never invalidates
    /// hidden tabs.
    final class AmbientNavigationModel: ObservableObject {
        @Published var pendingAmbientJump: AmbientJumpTarget? = nil
    }

    let tabSelection = TabSelectionModel()
    let settingsNavigation = SettingsNavigationModel()
    let coverBackdrops = CoverBackdropModel()
    let ambientNavigation = AmbientNavigationModel()

    var selectedTab: Tab {
        get { tabSelection.selectedTab }
        set {
            if tabSelection.selectedTab != newValue {
                tabSelection.selectedTab = newValue
            }
        }
    }

    var selectedSettingsCategory: SettingsCategory {
        get { settingsNavigation.selectedCategory }
        set {
            if settingsNavigation.selectedCategory != newValue {
                settingsNavigation.selectedCategory = newValue
            }
        }
    }
    /// Live AppKit window visibility/occlusion tracking (defaults to `true` for off-screen preview tests).
    @Published var isMainWindowVisibleOnScreen: Bool = true
    @Published var isMainWindowKey: Bool = true
    /// True only while the main Yap window is visible on screen, unoccluded, and key.
    var isWindowAnimating: Bool {
        isMainWindowVisibleOnScreen && isMainWindowKey
    }
    @Published var homeStatsStyle: HomeStatsStyle =
        UserDefaults.standard.string(forKey: HomeStatsStyle.storageKey).flatMap(HomeStatsStyle.init(rawValue:)) ?? .timeline
    @Published var showsHomeStats: Bool =
        UserDefaults.standard.object(forKey: HomeStatsStyle.visibilityKey) as? Bool ?? true
    @Published var vibeLayoutStyle: VibeLayoutStyle =
        UserDefaults.standard.string(forKey: VibeLayoutStyle.storageKey).flatMap(VibeLayoutStyle.init(rawValue:)) ?? .almanac
    let undoManager = UndoManager()
    let osmoEngine: OsmoEngine
    @Published var config: Config
    @Published var state: DaemonState
    @Published var phaseLabel: String = "Starting…"
    @Published var statusColor: Color = .orange
    @Published var isRecordingDictation: Bool = false
    @Published var isTranscribing: Bool = false
    @Published var loginItemEnabled: Bool = LoginItem.isEnabled
    @Published var loginItemNote: String? = nil
    @Published var fnKeyFree: Bool = SystemChecks.isFnKeyFree
    @Published private(set) var historyEntries: [HistoryEntry] = []
    /// The history grouped by day, with dates parsed once rather than on every redraw.
    @Published private(set) var historyDays: [HistoryDay] = []
    private(set) var historyFilters = HistorySnapshot.FilterSummary()
    @Published private(set) var stats = DictationStats()
    @Published private(set) var modelMeasuredStats: [String: ModelMeasuredStats] = [:]
    /// The latest take, kept only in memory so the window can show it landing.
    @Published var lastDictation: LastDictation?
    @Published var hotkeyDisplay: String = "fn"
    @Published var hotkeyIsModifierOnly: Bool = true
    @Published var hotkeyError: String? = nil
    @Published var modelCacheStamp: Int = 0
    @Published var showOnboarding: Bool = false
    @Published var onboardingStep = 0
    @Published var updateStatus: UpdateStatus = .idle
    /// One-time notice shown on Home when an existing install is auto-switched to the new default
    /// speculative MLX AI Polish dictation flow.
    @Published var defaultUpgradeNotice: String? = UserDefaults.standard.string(forKey: Config.pendingUpgradeNoticeKey)

    func dismissDefaultUpgradeNotice() {
        defaultUpgradeNotice = nil
        UserDefaults.standard.removeObject(forKey: Config.pendingUpgradeNoticeKey)
    }
    /// The release whose banner was closed. It stays closed for that release only.
    @Published var dismissedUpdateTag: String? = UserDefaults.standard.string(forKey: AppStore.dismissedUpdateKey) {
        didSet {
            guard dismissedUpdateTag != oldValue else { return }
            UserDefaults.standard.set(dismissedUpdateTag, forKey: AppStore.dismissedUpdateKey)
        }
    }
    /// Set to scroll Settings to a specific section; cleared once it has scrolled.
    var focusUpdatesPending: Bool {
        get { settingsNavigation.focusUpdatesPending }
        set {
            if settingsNavigation.focusUpdatesPending != newValue {
                settingsNavigation.focusUpdatesPending = newValue
            }
        }
    }
    var focusSettingsAnchor: String? {
        get { settingsNavigation.focusSettingsAnchor }
        set {
            if settingsNavigation.focusSettingsAnchor != newValue {
                settingsNavigation.focusSettingsAnchor = newValue
            }
        }
    }
    /// Corrections learned from the user's edits (pending and active; forgotten ones are hidden).
    @Published var learned: [LearnedEntry] = []
    /// Set when a correction is newly remembered, until Settings → Vocabulary is viewed.
    @Published var hasUnseenLearned = false

    // Meeting Notetaker state
    @Published var isRecordingMeeting: Bool = false
    @Published var isMeetingPaused: Bool = false
    @Published var isFinalizingMeeting: Bool = false
    @Published var activeMeetingId: String? = nil
    @Published var finalizingMeetingIds: Set<String> = []
    @Published var meetingActiveTitle: String = ""
    @Published var meetingActiveCaptureMode: MeetingCaptureMode = .dualChannel
    @Published var meetingElapsedSeconds: Double = 0
    @Published var meetingStatusMessage: String? = nil
    @Published var meetingSystemAudioWarning: Bool = false
    @Published var meetingLiveSegments: [MeetingSegment] = []
    @Published var activeMeetingNotes: String = ""
    /// Timestamped moments (bookmarks and notes) of the live meeting, oldest first.
    @Published var activeMeetingMoments: [MeetingMoment] = []
    /// Moments of the meeting open for review.
    @Published var selectedMeetingMoments: [MeetingMoment] = []
    /// Set when a moment's `[14:22]` is clicked; the transcript seeks, scrolls and highlights it.
    @Published var meetingMomentJump: MeetingMomentJump? = nil
    @Published var viewingLiveMeeting: Bool = false
    @Published var showingSpeakerProfiles: Bool = false
    @Published var meetingModelsReady: Bool = MeetingModelsSetup.isReady
    @Published var isSettingUpMeetingModels: Bool = false
    @Published var meetingSetupMessage: String? = nil
    /// Download state of the optional meeting enhancement models (Mood, LocalVQE, CAM++).
    @Published var enhancementModels: [MeetingEnhancementModel: MeetingEnhancementModelState] =
        AppStore.diskEnhancementModelStates()
    /// Tier currently selected in Onboarding ("Local AI Pack & Storage") before clicking Next.
    @Published var onboardingSelectedTier: ModelStorageTier? = nil
    @Published var historyRevision: Int = 0
    @Published var meetingsRevision: Int = 0
    @Published var vibeScanInProgress: Bool = false
    @Published var vibeScanStatus: String? = nil
    /// Active full-bleed Apple Music cover backdrops for top-bar surfaces (Home Horizon, Ambient & Voice Vibes).
    var homeCoverBackdrop: WindowCoverBackdrop? {
        get { coverBackdrops.homeCoverBackdrop }
        set {
            if coverBackdrops.homeCoverBackdrop != newValue {
                coverBackdrops.homeCoverBackdrop = newValue
            }
        }
    }
    @Published var homeCoverManifest: HomeDayCoverManifest? = nil
    @Published var homeCoverImage: NSImage? = nil
    @Published var homeCoverRevision: Int = 0
    @Published var isGeneratingHomeCover: Bool = false
    var ambientCoverBackdrop: WindowCoverBackdrop? {
        get { coverBackdrops.ambientCoverBackdrop }
        set {
            if coverBackdrops.ambientCoverBackdrop != newValue {
                coverBackdrops.ambientCoverBackdrop = newValue
            }
        }
    }
    var vibesCoverBackdrop: WindowCoverBackdrop? {
        get { coverBackdrops.vibesCoverBackdrop }
        set {
            if coverBackdrops.vibesCoverBackdrop != newValue {
                coverBackdrops.vibesCoverBackdrop = newValue
            }
        }
    }
    /// Active Meeting Detail cover state pushed by `HomeNotetakerView` so the full-width outer
    /// workspace backdrop (spanning Meeting Detail + Notes companion rail) stays live-synced.
    var meetingDetailCoverId: String? {
        get { coverBackdrops.meetingDetailCoverId }
        set {
            if coverBackdrops.meetingDetailCoverId != newValue {
                coverBackdrops.meetingDetailCoverId = newValue
            }
        }
    }
    var meetingDetailCoverBackdrop: WindowCoverBackdrop? {
        get { coverBackdrops.meetingDetailCoverBackdrop }
        set {
            if coverBackdrops.meetingDetailCoverBackdrop != newValue {
                coverBackdrops.meetingDetailCoverBackdrop = newValue
            }
        }
    }
    var meetingDetailGeneratingCoverId: String? {
        get { coverBackdrops.meetingDetailGeneratingCoverId }
        set {
            if coverBackdrops.meetingDetailGeneratingCoverId != newValue {
                coverBackdrops.meetingDetailGeneratingCoverId = newValue
            }
        }
    }

    /// Test/preview hooks so off-screen WindowPreviewTests never trigger disk/GPU cover generation.
    var previewHomeCoverURL: URL? = nil
    var previewHomeCoverManifest: HomeDayCoverManifest? = nil
    var previewHistoryDayCovers: [String: URL] = [:]
    private var homeCoverTask: Task<Void, Never>?
    private var historyTask: Task<Void, Never>?
    @Published private(set) var imageModelAvailable = false
    @Published private(set) var rewriteEngineAvailable = false
    private var availabilityTask: Task<Void, Never>?
    var lastVibeReport: VibeAnalytics.Report?
    let vibeTranscripts = VibeTranscriptCache()

    func refreshModelAvailability() {
        availabilityTask?.cancel()
        availabilityTask = Task { @MainActor [weak self] in
            let (image, rewrite) = await PageLoading.run {
                (LocalImageGenerator.isCached, SpeechRewriter.isEngineAvailable)
            }
            guard !Task.isCancelled, let self else { return }
            if imageModelAvailable != image { imageModelAvailable = image }
            if rewriteEngineAvailable != rewrite { rewriteEngineAvailable = rewrite }
        }
    }

    var onRegenerateHomeCover: (() -> Void)?
    var onStepHomeCoverAesthetic: ((Int) -> Void)?
    var onSelectHomeCoverVersion: ((HomeDayCoverVersion) -> Void)?

    var hasActiveHomeCover: Bool {
        selectedTab == .home
            && !showOnboarding
            && !isInMeetingFocusWorkspace
            && !showingSpeakerProfiles
            && !needsPermission
            && homeCoverBackdrop != nil
    }

    var showsHomeHeaderChrome: Bool {
        selectedTab == .home
            && !showOnboarding
            && !isInMeetingFocusWorkspace
            && !showingSpeakerProfiles
            && !needsPermission
    }

    var activeWindowCoverBackdrop: WindowCoverBackdrop? {
        switch selectedTab {
        case .home:
            return (!showingSpeakerProfiles && !needsPermission) ? homeCoverBackdrop : nil
        case .ambient:
            return config.ambientAlbumArtEnabled ? ambientCoverBackdrop : nil
        case .vibes:
            return config.vibeAlbumArtEnabled ? vibesCoverBackdrop : nil
        default:
            return nil
        }
    }

    /// Reads ONLY an already-cached Home cover from disk (or preview override) — zero GPU work.
    /// Before 150 words / when no cover exists for today, clears the backdrop so Home stays 100% clean.
    func refreshCachedHomeCover(now: Date = Date(), calendar: Calendar = .current) {
        homeCoverTask?.cancel()
        let preview = previewHomeCoverURL
        let manifest = previewHomeCoverManifest
        homeCoverTask = Task { @MainActor [weak self] in
            let result = await PageLoading.run {
                DaySleeve.load(dayKey: HomeDayCoverEvolution.dayKey(for: now, calendar: calendar),
                               preview: preview, manifest: manifest)
            }
            guard !Task.isCancelled, let self else { return }
            self.homeCoverManifest = result?.manifest
            self.homeCoverImage = result?.asset.image
            self.homeCoverBackdrop = result.map {
                WindowCoverBackdrop(imagePath: $0.url.path, palette: $0.asset.palette, height: 224,
                                    opacity: 0.56, revision: self.homeCoverRevision, maskOpaqueStop: 0.44,
                                    scrimStyle: .horizon, blurStyle: .progressiveHome)
            }
        }
    }

    /// Computes today's dictation word volume, last-60-minute pace, and peak hour for Home cover prompts & captions.
    func todayDictationMetrics(now: Date = Date(), calendar: Calendar = .current) -> (wordsToday: Int, lastHourWords: Int, peakHour: Int?) {
        let startOfToday = calendar.startOfDay(for: now)
        let hourCutoff = now.addingTimeInterval(-3600)
        var wordsToday = 0
        var lastHourWords = 0
        var wordsByHour: [Int: Int] = [:]

        for item in historyDays.lazy.flatMap(\.items) {
            guard let date = item.date, date >= startOfToday else { continue }
            let count = item.wordCount
            guard count > 0 else { continue }
            wordsToday += count
            if date >= hourCutoff {
                lastHourWords += count
            }
            let hour = calendar.component(.hour, from: date)
            wordsByHour[hour, default: 0] += count
        }

        let peakHour = wordsByHour.max(by: { $0.value < $1.value })?.key
        return (wordsToday, lastHourWords, peakHour)
    }
    var onTestTTSVoice: (() -> Void)?
    private(set) var timelineRevision = 0
    private var cachedOpenLoopGroups: (revision: Int, groups: [AmbientOpenLoopGroup])?
    @Published private(set) var homeLibrary = HomeLibrarySnapshot()
    @Published private(set) var meetingSessions: [MeetingSessionRecord] = [] {
        didSet { timelineRevision &+= 1 }
    }
    @Published var ambientSnapshot = AmbientRecordingController.Snapshot()
    @Published var ambientSearchStatus = ""
    var onReloadAmbientSearch: (() -> Void)?
    @Published var openLoops: [AmbientOpenLoop] = AmbientOpenLoopStore.load() {
        didSet { timelineRevision &+= 1 }
    }

    var homeOpenLoopGroups: [AmbientOpenLoopGroup] {
        if let cached = cachedOpenLoopGroups, cached.revision == timelineRevision {
            return cached.groups
        }
        let stripItems = openLoops.filter(\.isVisibleOnStrip)
        let groups = AmbientOpenLoopStore.grouped(loops: stripItems, sessions: meetingSessions)
        cachedOpenLoopGroups = (timelineRevision, groups)
        return groups
    }
    @Published var ambientCues: [AmbientTimelineCue] = AmbientTimelineStore.loadCues() {
        didSet { timelineRevision &+= 1 }
    }
    var onPinAmbientNow: (() -> Void)?
    var onForgetAmbientMoment: ((String) -> Void)?
    /// Test/preview hook: transcripts, saved items and view state for the Ambient Timeline, so
    /// off-screen renders never read disk. Always nil in the running app.
    var ambientPreview: AmbientTimelinePreview?
    /// Test/preview hook: deterministic resource timeline monitor & reference clock for Settings → Resources.
    var resourcePreviewMonitor: ResourceUsageMonitor?
    var resourcePreviewNow: Date?
    /// Save / unsave a whole ambient moment (protects its audio from eviction). Serialized with
    /// open-episode slice commits by `AmbientRecordingController`. Bumps `meetingsRevision`.
    var onToggleAmbientSaved: ((_ sessionId: String, _ saved: Bool) -> Void)?
    /// Inline speaker rename on the Ambient Timeline. `enrollVoiceprint` mirrors the
    /// "Save Voice ID" checkbox (default off for far-field ambient). Bumps `meetingsRevision`.
    var onRenameAmbientSpeaker: ((
        _ sessionId: String, _ speakerId: String, _ name: String, _ markAsSelf: Bool, _ enrollVoiceprint: Bool
    ) -> Void)?
    /// 1-click confirm (or switch) of an unsure `Mayank ?` speaker: applies `name`, clears the
    /// `?`, and adds this sample to that person's Voice ID when `addSampleToVoiceID` is on.
    /// Works for Ambient moments and saved meetings. Bumps `meetingsRevision`.
    var onConfirmAmbientSpeaker: ((
        _ sessionId: String, _ speakerId: String, _ name: String, _ addSampleToVoiceID: Bool
    ) -> Void)?
    /// "Mark as Unknown": back to `Speaker N`, and Yap stops guessing that speaker.
    var onMarkAmbientSpeakerUnknown: ((_ sessionId: String, _ speakerId: String) -> Void)?
    var onReviewSpeakerTurns: ((_ sessionId: String, _ speakerID: String, _ review: SpeakerTurnReview) -> Void)?
    /// Bookmark / un-bookmark one transcript turn (a saved quote). Any saved quote protects the
    /// parent moment's whole audio. Bumps `meetingsRevision`.
    var onToggleAmbientTurnBookmark: ((
        _ sessionId: String, _ segmentId: String?, _ start: Double, _ end: Double,
        _ quote: String, _ speakerNames: [String]
    ) -> Void)?

    /// Convenience for the Ambient Timeline: bookmark / un-bookmark `segment` of `sessionId`.
    func toggleAmbientTurnBookmark(sessionId: String, segment: MeetingSegment, speakerName: String) {
        let name = speakerName.trimmingCharacters(in: .whitespacesAndNewlines)
        onToggleAmbientTurnBookmark?(
            sessionId, segment.id, segment.start, segment.end, segment.text, name.isEmpty ? [] : [name])
    }

    /// All Saved ambient items across days (Saved moments + moments with bookmarked quotes).
    func ambientSavedItems() -> [AmbientSavedItem] {
        AmbientTimelineStore.savedItems(from: meetingSessions)
    }

    /// Moves an ambient moment into MEETINGS (`isAmbient = false`); optionally opens it.
    func promoteAmbientToMeeting(id: String, open: Bool = false) {
        meetingIOQueue.async { [weak self] in
            let doc = AmbientTimelineStore.promoteToMeeting(id: id)
            DispatchQueue.main.async {
                guard let self else { return }
                self.reloadMeetings()
                if open, doc != nil { self.openMeetingDetail(id: id) }
            }
        }
    }

    /// Opens the full meeting detail (speaker renaming, notes, multitrack) on Home.
    func openMeetingDetail(id: String) {
        showingSpeakerProfiles = false
        viewingLiveMeeting = false
        selectedTab = .home
        selectMeeting(id: id)
    }

    /// A request for the Ambient tab to open one moment (consumed by `AmbientTimelineView`).
    var pendingAmbientJump: AmbientJumpTarget? {
        get { ambientNavigation.pendingAmbientJump }
        set {
            if ambientNavigation.pendingAmbientJump != newValue {
                ambientNavigation.pendingAmbientJump = newValue
            }
        }
    }

    /// Opens an ambient moment on the Ambient tab, never in MEETINGS: the timeline switches to its
    /// day and expands it, and with `focused` opens the conversation reader scoped to the
    /// conversation around `timestampSeconds`. Leaves `selectedMeetingId` alone.
    func openAmbientMoment(id: String, at timestampSeconds: Double? = nil, focused: Bool = false) {
        pendingAmbientJump = AmbientJumpTarget(
            sessionId: id, timestampSeconds: timestampSeconds.map { max(0, $0) }, openFocusedView: focused)
        showingSpeakerProfiles = false
        selectedTab = .ambient
    }

    /// "Jump to moment" on an open loop: an ambient loop opens its conversation on the Ambient
    /// tab; a loop from a recorded meeting opens that meeting at the moment it was said.
    func openOpenLoopSession(id: String, at timestampSeconds: Double) {
        if meetingSessions.first(where: { $0.id == id })?.isAmbient == true {
            openAmbientMoment(id: id, at: timestampSeconds, focused: true)
            return
        }
        prepareMeetingJump(id: id, at: timestampSeconds)
        showingSpeakerProfiles = false
        viewingLiveMeeting = false
        selectMeeting(id: id)
    }

    /// A jump waiting for its meeting's transcript and audio to load (see `jumpToMeetingAudio`).
    var pendingMeetingJump: MeetingMomentJump?

    /// Queues a jump to `seconds` in a saved session: it fires as soon as that session's
    /// transcript is open, and again to start playback once its audio has loaded. Select the
    /// session after calling this.
    func prepareMeetingJump(id: String, at seconds: Double) {
        let jump = MeetingMomentJump(meetingId: id, timestampSeconds: max(0, seconds), segmentId: nil)
        if selectedMeetingDocument?.id == id {
            pendingMeetingJump = nil
            meetingMomentJump = jump
        } else {
            pendingMeetingJump = jump
        }
    }

    /// Fires `open_loop.changed` for a user check-off / reopen / dismiss (set by the app).
    var onOpenLoopChanged: ((AmbientOpenLoop, OpenLoopChange) -> Void)?

    func toggleOpenLoop(id: String) {
        guard let current = openLoops.first(where: { $0.id == id }) else { return }
        openLoops = AmbientOpenLoopStore.setCompleted(id: id, completed: !current.completed)
        if let updated = openLoops.first(where: { $0.id == id }) {
            onOpenLoopChanged?(updated, updated.completed ? .completed : .reopened)
        }
    }

    func removeMeetingLoops(id: String, from url: URL = AmbientOpenLoopStore.defaultURL) {
        openLoops = AmbientOpenLoopStore.prune(sessionIds: [id], in: url)
    }

    func deleteOpenLoop(id: String) {
        let removed = openLoops.first(where: { $0.id == id })
        openLoops = AmbientOpenLoopStore.delete(id: id)
        if let removed { onOpenLoopChanged?(removed, .dismissed) }
    }

    func dismissAllDoneOpenLoops() {
        let removed = openLoops.filter { $0.isVisibleOnStrip && $0.completed }
        openLoops = AmbientOpenLoopStore.dismissAllCompleted()
        for item in removed {
            onOpenLoopChanged?(item, .dismissed)
        }
    }
    @Published var meetingStorageStats = MeetingRetentionManager.StorageStats()
    @Published private(set) var speakerProfiles: [SpeakerVoiceprintStore.Entry] = []
    @Published private(set) var speakerMeetingCounts: [String: Int] = [:]
    @Published var isRecordingVoiceSample: Bool = false
    @Published var isProcessingVoiceSample: Bool = false
    @Published var voiceSampleStatusMessage: String? = nil
    // Nearby (Voice ID sync now, multi-mic rooms later)
    @Published var nearbySnapshot = NearbySnapshot.empty
    @Published var trustedPeers: [TrustedPeer] = []
    /// iPhone Sync state, observed by its own Settings section only.
    let phoneSync = PhoneSyncModel()
    /// Nearby Macs asking to connect to this one, oldest first (drives the floating approval panel).
    @Published var pendingPairingRequests: [CollabPairingRequest] = []
    @Published var voiceprintSyncPhase: VoiceprintSyncPhase = .idle
    /// One-line note after another Mac sent Voice IDs here.
    @Published var voiceprintSyncNotice: String? = nil
    @Published var selfVoiceEnrollment: SelfVoiceEnrollmentState = .idle
    // Live collaborative rooms
    /// Nearby Yappers recording or hosting a room (drives the Meetings banner).
    @Published var nearbyRooms: [NearbyRoomAnnouncement] = []
    /// Nearby Yappers currently advertising Always-On Ambient listening (`amb=1`).
    @Published var nearbyAmbientListeners: [NearbyAmbientListener] = []
    /// Display names of nearby Yappers currently self-muted on this Mac's Ambient listener.
    @Published var activeAmbientMutedPeers: [String] = []
    /// Detailed read-only summaries of nearby Yappers currently self-muted on this Mac's Ambient listener.
    @Published var activeAmbientMutedPeerSummaries: [AmbientMutedPeerSummary] = []
    /// When true, the Option C Nearby Ambient status rail is folded into a compact TopBar chip.
    @Published var nearbyAmbientRailHidden: Bool = false
    func dismissNearbyAmbientRail() {
        if nearbyAmbientListeners.isEmpty {
            recentlyStoppedAmbientListener = nil
        } else {
            nearbyAmbientRailHidden = true
        }
    }

    func revealNearbyAmbientRail() {
        if !selectedTab.showsNearbyAmbientRail { selectedTab = .ambient }
        nearbyAmbientRailHidden = false
    }

    /// Short transient notice (~4 s) shown in the rail after a nearby Ambient listener stops.
    @Published var recentlyStoppedAmbientListener: NearbyAmbientStoppedNotice? = nil
    /// Non-nil presents the No-Voice-ID quick setup sheet/popover before sending a self-mute.
    @Published var nearbyAmbientVoiceCheckTarget: NearbyAmbientVoiceCheckRequest? = nil {
        didSet {
            if let oldValue, oldValue.id != nearbyAmbientVoiceCheckTarget?.id {
                onCancelQuickVoiceCheck?()
                nearbyAmbientQuickVoiceCheckState = .choose
            }
        }
    }
    /// Live phase of the 5-second voice check inside `NearbyAmbientVoiceCheckSheet`.
    @Published var nearbyAmbientQuickVoiceCheckState: NearbyAmbientQuickVoiceCheckState = .choose
    @Published var roomJoinPhase: RoomJoinPhase = .idle
    /// Banner ids the user chose "Record Solo" for (hidden until that Yapper stops).
    @Published var dismissedNearbyRoomIds: Set<String> = []
    /// Room membership / roles / merge prompt. Changes only on membership events, never per level.
    @Published var collabRoom: CollabRoomSnapshot = .idle
    /// Voice IDs room-mates shared during the open meeting that aren't saved here yet.
    @Published var selectedMeetingRoomVoiceIDs: [VoiceprintSyncCard] = []
    /// Whether the walkthrough (or Settings) has explained Nearby; discovery waits for it.
    @Published private(set) var nearbyIntroSeen: Bool = UserDefaults.standard.bool(forKey: AppStore.nearbyIntroKey)
    @Published var selectedMeetingId: String? = nil
    @Published private(set) var selectedMeetingDocument: MeetingTranscriptDocument? = nil {
        didSet { documentRevision &+= 1 }
    }
    private(set) var documentRevision = 0
    @Published private(set) var loadingMeetingDetail = false
    @Published private(set) var selectedMeetingLiveSegments: [MeetingSegment] = []
    @Published var selectedMeetingNotes: String = ""
    /// Per-meeting manual override for the right-hand Notes pane while reviewing a saved meeting.
    /// `nil` means auto: visible only when the meeting has notes or moments, hidden when empty so
    /// the multitrack timeline and transcript use the full window width.
    @Published var meetingNotesPaneOverride: Bool? = nil

    var selectedMeetingHasNotesOrMoments: Bool {
        !selectedMeetingNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !selectedMeetingMoments.isEmpty
    }

    /// The right-hand companion rail (Notes, plus Agent panels when present) while reviewing a
    /// saved meeting. An explicit user choice wins; otherwise it shows when the meeting has notes
    /// or moments, or when it was first opened with agent panels and nothing else.
    var showsSavedMeetingCompanionRail: Bool {
        if let override = meetingNotesPaneOverride { return override }
        return selectedMeetingHasNotesOrMoments || initialAutoOpenForAgentPanels
    }

    var showsSavedMeetingNotesPane: Bool { showsSavedMeetingCompanionRail }

    // Dynamic per-meeting agent panels (`agent_panels.json` + `agent_panel_state.json`).
    @Published var selectedMeetingAgentSurface: MeetingAgentSurface? = nil
    @Published var selectedMeetingAgentPanelState = MeetingAgentPanelState()
    @Published var companionRailTab: CompanionRailTab = .notes
    /// Panels arrived or changed while the rail was collapsed or showing Notes.
    @Published var hasUnseenAgentPanelsUpdate = false
    /// Set only when a meeting is opened with agent panels and no notes/moments.
    @Published private(set) var initialAutoOpenForAgentPanels = false
    /// True between a selection change and its first load, so that load decides the rail layout
    /// (and is never mistaken for a live arrival).
    private var pendingCompanionRailDecision = false

    /// Panels with something to draw, with the user's check-offs applied.
    var selectedMeetingRenderablePanels: [AgentPanel] {
        guard let surface = selectedMeetingAgentSurface else { return [] }
        return surface.merged(with: selectedMeetingAgentPanelState).renderablePanels
    }

    var selectedMeetingHasAgentPanels: Bool {
        !(selectedMeetingAgentSurface?.renderablePanels.isEmpty ?? true)
    }

    // Event hooks (Settings → Agents).
    @Published var lylaCommands = HookEngineSnapshot()
    @Published var lylaDiagnostics: LylaDiagnostics?
    var reloadLylaCommands: (() -> Void)?
    @Published var hooksSnapshot = HookEngineSnapshot()
    @Published var hookTestResults: [String: HookRunRecord] = [:]
    @Published var testingHookIds: Set<String> = []
    @Published var briefReminderError: String?
    @Published private(set) var briefReminderKeys = Set(MeetingReminderSync.savedLinks().keys)
    func refreshBriefReminderKeys() {
        briefReminderKeys = Set(MeetingReminderSync.savedLinks().keys)
    }
    @Published var hookActionError: String? = nil
    var hooksDocument: HookStoreDocument { hooksSnapshot.document }
    var hookApprovalStates: [String: HookApprovalStatus] { hooksSnapshot.approvals }
    var recentHookRuns: [HookRunRecord] { hooksSnapshot.recentRuns }
    private let selectionQueue = DispatchQueue(label: "yap.meeting.selection", qos: .userInitiated)
    private let meetingIOQueue = DispatchQueue(label: "yap.meeting.store.io", qos: .userInitiated)
    // A detail selection supersedes an older detail read, never the library refresh
    // requested just before it (e.g. finalize, rename or promote and open).
    private var libraryLoadGeneration: UInt64 = 0
    private var selectionGeneration: UInt64 = 0
    /// Disables background disk reloads in deterministic UI preview tests.
    var skipDiskMeetingReload: Bool = false
    /// Disables live filesystem agent probing in deterministic UI preview tests.
    var skipDiskAgentSkillRefresh: Bool = false
    /// Preview hook to render the Settings → AI Advanced disclosure expanded.
    var previewExpandAIAdvanced: Bool = false
    /// Optional preview playback state for deterministic Multitrack UI rendering tests.
    var previewAudioState: (duration: Double, currentTime: Double, micBins: [Float], sysBins: [Float])? = nil
    /// Optional preview timeline state (zoom, hover, sound filter) for deterministic renders.
    var previewTimeline: MeetingTimelinePreviewState? = nil
    /// Optional transcript search query applied when a preview meeting opens.
    var previewTranscriptSearch: String? = nil
    /// Optional deterministic cover art URLs for off-screen preview tests (never set in production).
    var previewMeetingCoverURL: URL? = nil
    var previewVibesCoverURL: URL? = nil
    var previewVibesReport: VibeAnalytics.Report? = nil

    // AI Coding-Agent Skill installer state
    @Published private(set) var agentSkillStatuses: [AgentSkillManager.AgentStatus] = []
    @Published private(set) var canonicalSkillState: AgentSkillManager.InstallState = .notInstalled
    @Published var agentSkillStatusMessage: String? = nil
    @Published var agentSkillErrorMessage: String? = nil
    @Published var isBusyWithAgentSkills: Bool = false
    private let agentSkillIOQueue = DispatchQueue(label: "yap.agent.skills.io", qos: .userInitiated)
    private var agentSkillRefreshGeneration: UInt64 = 0

    private static let dismissedUpdateKey = "yap.updater.dismissedTag"
    static let nearbyIntroKey = "yap.collab.introSeen"

    /// Pins the walkthrough's demo to one moment, for rendering previews.
    var pinnedDemoPhase: DictationDemoPhase?

    // Callbacks wired by AppDelegate
    var onTogglePaused: ((Bool) -> Void)?
    var onApplyConfig: ((Config) -> Void)?
    var onSelectModel: ((ModelID) -> Void)?
    var onSuspendHotkey: ((Bool) -> Void)?
    var onRequestAccessibility: (() -> Void)?
    var onRequestMicrophone: (() -> Void)?
    var onOpenSystemSettings: ((String) -> Void)?
    var onOpenKeyboardSettings: (() -> Void)?
    var onCopyText: ((String) -> Void)?
    var onCheckForUpdates: (() -> Void)?
    var onInstallUpdate: (() -> Void)?
    var onOpenReleaseNotes: (() -> Void)?
    var onShowChangelog: (() -> Void)?
    var levelProvider: (() -> Float)?
    var meetingMicLevelProvider: (() -> Float)?
    var meetingSystemLevelProvider: (() -> Float)?
    /// Pulled by the participant bar's `TimelineView` (never published per frame).
    var collabLevelsProvider: (() -> [String: AudioLevelTelemetry])?
    var onJoinNearbyRoom: ((_ peerId: String) -> Void)?
    var onCancelRoomJoin: (() -> Void)?
    /// Nearby Ambient self-mute hooks (wired by `AppDelegate` to `CollabService`).
    var onMuteSelfFromAmbient: ((_ peerId: String, _ scope: AmbientMuteScope, _ eraseLastSeconds: Double?) -> Void)?
    var onMuteSelfFromAllAmbient: ((_ scope: AmbientMuteScope, _ eraseLastSeconds: Double?) -> Void)?
    var onUnmuteSelfFromAmbient: ((_ peerId: String) -> Void)?
    var onUnmuteSelfFromAllAmbient: (() -> Void)?
    var onEraseLastAmbientMinutes: ((_ peerId: String, _ minutes: Double) -> Void)?
    var onSetAmbientTalkMute: ((_ peerIds: [String], _ active: Bool, _ scope: AmbientMuteScope) -> Void)?
    var onStartQuickVoiceCheck: ((_ request: NearbyAmbientVoiceCheckRequest) -> Void)?
    var onCancelQuickVoiceCheck: (() -> Void)?

    /// Initiates self-mute for `peerIds` (or all nearby listeners if empty). If no self Voice ID
    /// is enrolled yet, presents the lightweight 5-second voice check / talk-mute setup sheet first.
    func requestMuteSelfFromAmbient(
        peerIds: [String] = [],
        scope: AmbientMuteScope = .always,
        eraseLastSeconds: Double? = nil
    ) {
        let targets = peerIds.isEmpty ? nearbyAmbientListeners.map(\.peerId) : peerIds
        guard !targets.isEmpty else { return }
        if selfVoiceProfile?.hasVoiceprint == true {
            for peerId in targets {
                onMuteSelfFromAmbient?(peerId, scope, eraseLastSeconds)
            }
            return
        }
        let primaryName = nearbyAmbientListeners.first { targets.contains($0.peerId) }?.displayName ?? "Nearby Mac"
        nearbyAmbientQuickVoiceCheckState = .choose
        nearbyAmbientVoiceCheckTarget = NearbyAmbientVoiceCheckRequest(
            peerIds: targets,
            primaryDisplayName: primaryName,
            scope: scope,
            eraseLastSeconds: eraseLastSeconds
        )
    }
    var onToggleCollabMute: (() -> Void)?
    var onRespondToRoomMerge: ((_ accept: Bool) -> Void)?
    var onSaveRoomVoiceIDs: ((_ meetingId: String) -> Void)?
    var onDismissRoomVoiceIDs: ((_ meetingId: String) -> Void)?
    var onStartMeeting: ((String?) -> Void)?
    var onResumeMeeting: ((String) -> Void)?
    var onStopMeeting: (() -> Void)?
    var onEndRoomForAll: (() -> Void)?
    var onTogglePauseMeeting: (() -> Void)?
    var onDeleteMeeting: ((String) -> Void)?
    var onTogglePinMeeting: ((_ id: String, _ pinned: Bool) -> Void)?
    var onSetAmbientPrivacyMute: ((_ muted: Bool, _ durationSeconds: TimeInterval?) -> Void)?
    var onForgetAmbient: ((AmbientRecordingController.ForgetWindow) -> Void)?
    var onEnforceStoragePolicy: (() -> Void)?
    var onCombineMeetings: ((_ ids: [String], _ title: String?, _ trashOriginals: Bool, _ completion: @escaping (Result<String, Error>) -> Void) -> Void)?
    var onRefinalizeMeeting: ((String) -> Void)?
    var onRenameMeetingSpeaker: ((String, String, String) -> Void)?
    var onTagMeetingSpeakerAsMe: ((String, String) -> Void)?
    var onRenameMeetingTitle: ((String, String) -> Void)?
    var onGenerateMeetingTitle: ((String) -> Void)?
    var onRenameActiveMeetingTitle: ((String) -> Void)?
    var onSaveMeetingNotes: ((String, String) -> Void)?
    /// Drops a bookmark in the live meeting; `true` also opens the Quick-Note composer.
    var onAddMeetingMoment: ((_ withNote: Bool) -> Void)?
    var onSetupMeetingModels: (() -> Void)?
    var onSelfProfileChanged: (() -> Void)?
    @Published private(set) var assigningSelfProfile = false
    var onSaveSpeakerProfile: ((_ oldName: String?, _ newName: String, _ role: String?, _ notes: String?, _ colorHex: String?) -> Void)?
    var onClearSpeakerVoiceprint: ((_ name: String) -> Void)?
    var onDeleteSpeakerProfile: ((_ name: String) -> Void)?
    var onRemoveSpeakerVoiceSample: ((_ speakerName: String, _ sampleId: String) -> Void)?
    var onAttachMeetingSpeakerSample: ((_ speakerName: String, _ candidate: MeetingStore.MeetingSpeakerEmbeddingCandidate, _ renameInMeeting: Bool) -> Void)?
    var onToggleRecordVoiceSample: ((_ speakerName: String) -> Void)?
    var onEnrollSelfVoiceID: (() -> Void)?
    /// Stops the Voice ID recording early and saves it (if long enough).
    var onFinishSelfVoiceID: (() -> Void)?
    var onCancelSelfVoiceID: (() -> Void)?
    var onSyncVoiceprintsWithPeer: ((_ peerId: String) -> Void)?
    /// Host: the code shown on the joining Mac, typed into the approval panel.
    var onSubmitHostPairingCode: ((_ requestId: String, _ code: String) -> Void)?
    /// Joining Mac: play the Yap Chime again.
    var onReplayRoomChime: (() -> Void)?
    var onApplyVoiceprintSync: ((_ pullIds: Set<String>, _ pushIds: Set<String>) -> Void)?
    var onCancelVoiceprintSync: (() -> Void)?
    var onRemoveTrustedPeer: ((_ deviceId: String) -> Void)?
    var onRespondToPairingRequest: ((_ requestId: String, _ allow: Bool, _ trust: Bool) -> Void)?
    /// Peer-to-peer Wi-Fi demand from views that need nearby Macs to be found quickly.
    var onSetNearbyDemand: ((_ reason: String, _ active: Bool) -> Void)?
    var onNearbyIntroSeen: (() -> Void)?
    var onDeleteHistoryEntry: ((HistoryEntry) -> Void)?
    var onEditLearned: ((_ id: String, _ heard: String, _ intended: String) throws -> Void)?
    var onPromoteLearned: ((String) -> Void)?
    var onForgetLearned: ((String) -> Void)?
    var onForgetAllLearned: (() -> Void)?
    /// A checklist item in an agent panel was clicked (persists state and fires `meeting.todo_toggled`).
    var onToggleAgentChecklistItem: ((
        _ meetingId: String, _ panelId: String, _ blockId: String, _ item: ChecklistItem, _ checked: Bool,
        _ previousChecked: Bool
    ) -> Void)?
    /// Persists a change to `agent_panel_state.json` (collapsed panels).
    var onUpdateAgentPanelState: ((_ meetingId: String, _ change: @escaping (inout MeetingAgentPanelState) -> Void) -> Void)?
    var onApproveHook: ((String) -> Void)?
    var onRemoveHook: ((String) -> Void)?
    var onSetHookEnabled: ((_ id: String, _ enabled: Bool) -> Void)?
    var onSetHooksEnabled: ((Bool) -> Void)?
    var onTestHook: ((String) -> Void)?
    var onClearHookHistory: (() -> Void)?

    func markLearnedSeen() {
        if hasUnseenLearned { hasUnseenLearned = false }
    }

    /// "Your Voice ID", if this Mac's user enrolled one.
    var selfVoiceProfile: SpeakerVoiceprintStore.Entry? {
        SpeakerVoiceprintStore.selfEntry(in: speakerProfiles)
    }

    var canAssignSelfProfile: Bool {
        !assigningSelfProfile && !isRecordingMeeting && !isFinalizingMeeting && finalizingMeetingIds.isEmpty &&
        !isRecordingVoiceSample && !isProcessingVoiceSample && !selfVoiceEnrollment.isBusy && voiceprintSyncPhase != .applying
    }

    func markSpeakerAsMe(_ plan: SpeakerVoiceprintStore.SelfAssignment, root: URL = MeetingStore.rootDirectory,
                         completion: @escaping (SpeakerVoiceprintStore.Entry?, String?) -> Void) {
        guard canAssignSelfProfile else {
            completion(nil, "Finish the current meeting or Voice ID operation first.")
            return
        }
        assigningSelfProfile = true
        meetingIOQueue.async { [weak self] in
            do {
                let owner = try SpeakerVoiceprintStore.markAsMe(plan, root: root)
                DispatchQueue.main.async {
                    self?.onSelfProfileChanged?()
                }
                let failures = try? MeetingStore.updateSelfLabels(from: plan.source.name, to: owner.name, root: root)
                let profiles = SpeakerVoiceprintStore.load(root: root)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.speakerProfiles = profiles
                    self.selfVoiceEnrollment = .idle
                    self.assigningSelfProfile = false
                    self.meetingsRevision &+= 1
                    self.reloadMeetings(root: root)
                    completion(owner, failures == 0 ? nil : "Your profile was saved, but some meeting labels couldn’t be updated.")
                }
            } catch {
                DispatchQueue.main.async {
                    self?.assigningSelfProfile = false
                    self?.reloadMeetings(root: root)
                    completion(nil, error.localizedDescription)
                }
            }
        }
    }

    /// Nearby has been explained; from now on discovery may start (and macOS may ask about Local Network).
    func markNearbyIntroSeen() {
        guard !nearbyIntroSeen else { return }
        nearbyIntroSeen = true
        UserDefaults.standard.set(true, forKey: Self.nearbyIntroKey)
        onNearbyIntroSeen?()
    }

    /// Test/preview hook: replaces the speaker profiles shown without touching disk.
    func setPreviewSpeakerProfiles(_ profiles: [SpeakerVoiceprintStore.Entry]) {
        skipDiskMeetingReload = true
        speakerProfiles = profiles
    }

    /// Test/preview hook: injects deterministic coding-agent statuses without touching the user's home directory.
    func setPreviewAgentSkills(
        _ statuses: [AgentSkillManager.AgentStatus],
        canonicalState: AgentSkillManager.InstallState = .notInstalled,
        expandAdvanced: Bool = false
    ) {
        skipDiskAgentSkillRefresh = true
        previewExpandAIAdvanced = expandAdvanced
        agentSkillStatuses = statuses
        canonicalSkillState = canonicalState
    }

    func refreshAgentSkills() {
        guard !skipDiskAgentSkillRefresh else { return }
        agentSkillRefreshGeneration &+= 1
        let gen = agentSkillRefreshGeneration
        let skillConfig = config.agentSkills
        agentSkillIOQueue.async { [weak self] in
            let manager = AgentSkillManager()
            let statuses = manager.detectAll(config: skillConfig)
            let canonical = manager.canonicalStatus(config: skillConfig)
            DispatchQueue.main.async {
                guard let self, self.agentSkillRefreshGeneration == gen else { return }
                self.agentSkillStatuses = statuses
                self.canonicalSkillState = canonical.state
            }
        }
    }

    func installAllAgentSkills(forceOverwriteConflicts: Bool = false) {
        guard !isBusyWithAgentSkills else { return }
        isBusyWithAgentSkills = true
        agentSkillErrorMessage = nil
        agentSkillStatusMessage = nil
        let skillConfig = config.agentSkills
        agentSkillIOQueue.async { [weak self] in
            let manager = AgentSkillManager()
            let result = manager.installAll(config: skillConfig, forceOverwriteConflicts: forceOverwriteConflicts)
            let statuses = manager.detectAll(config: skillConfig)
            let canonical = manager.canonicalStatus(config: skillConfig)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isBusyWithAgentSkills = false
                self.agentSkillStatuses = statuses
                self.canonicalSkillState = canonical.state
                if let firstFailure = result.failures.first {
                    self.agentSkillErrorMessage = "Failed for \(firstFailure.0): \(firstFailure.1)"
                } else if result.conflictCount > 0 {
                    self.agentSkillErrorMessage = "Skipped \(result.conflictCount) existing non-Yap folder(s)."
                } else {
                    let agentCount = statuses.filter { $0.isTargeted && $0.installState == .installed }.count
                    if agentCount > 0 {
                        self.agentSkillStatusMessage = "Installed globally for \(agentCount) \(agentCount == 1 ? "agent" : "agents")."
                    } else {
                        self.agentSkillStatusMessage = "Installed to \(skillConfig.canonicalSkillsDir)."
                    }
                }
            }
        }
    }

    func uninstallAllAgentSkills() {
        guard !isBusyWithAgentSkills else { return }
        isBusyWithAgentSkills = true
        agentSkillErrorMessage = nil
        agentSkillStatusMessage = nil
        let skillConfig = config.agentSkills
        agentSkillIOQueue.async { [weak self] in
            let manager = AgentSkillManager()
            let result = manager.uninstallAll(config: skillConfig)
            let statuses = manager.detectAll(config: skillConfig)
            let canonical = manager.canonicalStatus(config: skillConfig)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isBusyWithAgentSkills = false
                self.agentSkillStatuses = statuses
                self.canonicalSkillState = canonical.state
                if let firstFailure = result.failures.first {
                    self.agentSkillErrorMessage = "Could not remove from \(firstFailure.0): \(firstFailure.1)"
                } else {
                    self.agentSkillStatusMessage = result.removedCount > 0
                        ? "Removed Yap skill from \(result.removedCount) \(result.removedCount == 1 ? "location" : "locations")."
                        : "Yap skill is not installed."
                }
            }
        }
    }

    func installSingleAgentSkill(id: String) {
        guard !isBusyWithAgentSkills else { return }
        isBusyWithAgentSkills = true
        agentSkillErrorMessage = nil
        agentSkillStatusMessage = nil
        let skillConfig = config.agentSkills
        agentSkillIOQueue.async { [weak self] in
            let manager = AgentSkillManager()
            let result = manager.installAgent(id: id, config: skillConfig)
            let statuses = manager.detectAll(config: skillConfig)
            let canonical = manager.canonicalStatus(config: skillConfig)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isBusyWithAgentSkills = false
                self.agentSkillStatuses = statuses
                self.canonicalSkillState = canonical.state
                if let firstFailure = result.failures.first {
                    self.agentSkillErrorMessage = "Failed for \(firstFailure.0): \(firstFailure.1)"
                } else if result.conflictCount > 0 {
                    self.agentSkillErrorMessage = "Skipped existing non-Yap folder."
                } else if let name = result.entries.first?.agentName {
                    self.agentSkillStatusMessage = "Installed for \(name)."
                }
            }
        }
    }

    func uninstallSingleAgentSkill(id: String) {
        guard !isBusyWithAgentSkills else { return }
        isBusyWithAgentSkills = true
        agentSkillErrorMessage = nil
        agentSkillStatusMessage = nil
        let skillConfig = config.agentSkills
        agentSkillIOQueue.async { [weak self] in
            let manager = AgentSkillManager()
            let result = manager.uninstallAgent(id: id, config: skillConfig)
            let statuses = manager.detectAll(config: skillConfig)
            let canonical = manager.canonicalStatus(config: skillConfig)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isBusyWithAgentSkills = false
                self.agentSkillStatuses = statuses
                self.canonicalSkillState = canonical.state
                if let firstFailure = result.failures.first {
                    self.agentSkillErrorMessage = "Could not remove from \(firstFailure.0): \(firstFailure.1)"
                } else if let name = result.entries.first?.agentName {
                    self.agentSkillStatusMessage = "Removed from \(name)."
                }
            }
        }
    }

    func setAgentTargeted(id: String, isCustom: Bool, detected: Bool, enabled: Bool) {
        updateConfig { cfg in
            if isCustom {
                if let idx = cfg.agentSkills.customAgents.firstIndex(where: { $0.id == id }) {
                    cfg.agentSkills.customAgents[idx].enabled = enabled
                }
            } else {
                cfg.agentSkills.disabledAgentIDs.removeAll { $0 == id }
                cfg.agentSkills.forcedEnabledAgentIDs.removeAll { $0 == id }
                if enabled && !detected {
                    cfg.agentSkills.forcedEnabledAgentIDs.append(id)
                } else if !enabled && detected {
                    cfg.agentSkills.disabledAgentIDs.append(id)
                }
            }
        }
        refreshAgentSkills()
    }

    init(config: Config, state: DaemonState, osmoEngine: OsmoEngine? = nil) {
        self.config = config
        self.state = state
        self.osmoEngine = osmoEngine ?? MainActor.assumeIsolated { OsmoEngine(config: config.osmoDive) }
        self.showOnboarding = !UserDefaults.standard.bool(forKey: "yap.completedOnboarding")
        reloadHistory()
    }

    func completeOnboarding() {
        UserDefaults.standard.set(true, forKey: "yap.completedOnboarding")
        markNearbyIntroSeen()
        withAnimation(.snappy(duration: 0.3)) {
            showOnboarding = false
        }
    }

    func reopenOnboarding() {
        onboardingStep = 0
        withAnimation(.snappy(duration: 0.3)) {
            showOnboarding = true
        }
    }

    func reloadHistory() {
        historyTask?.cancel()
        historyTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            let snapshot = await PageLoading.run { HistorySnapshot(History.entries(limit: 200)) }
            guard !Task.isCancelled, let self else { return }
            self.applyHistory(snapshot)
            self.historyRevision &+= 1
        }
    }

    /// Retroactively tags meetings on disk with SenseVoice mood labels
    /// (no re-transcription required) so the Vibes dashboard & speaker leaderboard populate immediately.
    /// Pass `forceRescan: true` to re-run SenseVoice across all meetings with audio on disk.
    func scanUntaggedMeetingsForMood(forceRescan: Bool = false) {
        guard !vibeScanInProgress, MeetingEmotionAnalyzer.isModelCached else { return }
        vibeScanInProgress = true
        vibeScanStatus = forceRescan ? "Rescanning meetings…" : "Scanning meetings…"
        Task.detached(priority: .utility) { [weak self] in
            let sessions = MeetingStore.listSessions()
            var targets: [(id: String, dir: URL, doc: MeetingTranscriptDocument)] = []
            for s in sessions {
                // Never touch a live recording / open ambient episode (its writer owns the file).
                guard s.status != .recording, s.status != .finalizing else { continue }
                let dir = MeetingStore.sessionDirectory(id: s.id)
                guard !MeetingStore.isSessionLocked(dir),
                      !AmbientVault.isSessionEncrypted(in: dir),
                      let doc = MeetingStore.loadTranscript(in: dir),
                      !doc.segments.isEmpty
                else { continue }
                let audioOffset = doc.audioStartOffsetSeconds ?? 0
                let untaggedLong = doc.segments.filter {
                    !$0.isProvisional && $0.parsedEmotion == nil && ($0.end - max($0.start, audioOffset)) >= 0.8
                }
                let hasAnyTag = doc.segments.contains { $0.parsedEmotion != nil }
                let alreadyScanned = (doc.moodScanVersion ?? 0) >= MeetingTranscriptDocument.currentMoodScanVersion
                if !forceRescan && alreadyScanned { continue }
                guard forceRescan || (!hasAnyTag && !untaggedLong.isEmpty) || untaggedLong.count >= 5 else { continue }
                targets.append((s.id, dir, doc))
            }
            let totalCount = targets.count
            for (idx, item) in targets.enumerated() {
                let status = "Mood \(idx + 1)/\(totalCount)…"
                await MainActor.run { [weak self] in
                    self?.vibeScanStatus = status
                }
                var rawMic = MeetingStorageTier.loadChannelSamples(channel: .mic, in: item.dir)
                let sys = MeetingStorageTier.loadChannelSamples(channel: .system, in: item.dir)
                if rawMic.isEmpty && sys.isEmpty {
                    rawMic = MeetingFinalizer.loadPlaybackSamples16k(in: item.dir)
                }
                let (mic, _) = MeetingBleedGate.normalizeQuietMicIfNeeded(rawMic)
                if mic.isEmpty && sys.isEmpty {
                    // Audio was pruned or never written — stamp moodScanVersion so this session
                    // never stays stuck forever in "N meetings haven't been read yet".
                    if !MeetingStore.isSessionLocked(item.dir),
                       var latest = MeetingStore.loadTranscript(in: item.dir),
                       (latest.moodScanVersion ?? 0) < MeetingTranscriptDocument.currentMoodScanVersion
                    {
                        latest.moodScanVersion = MeetingTranscriptDocument.currentMoodScanVersion
                        try? MeetingStore.saveTranscript(latest, in: item.dir)
                    }
                    continue
                }
                let audioOffset = item.doc.audioStartOffsetSeconds ?? 0
                let segmentsToScan: [MeetingSegment] = forceRescan
                    ? item.doc.segments
                    : item.doc.segments.filter {
                        !$0.isProvisional && $0.parsedEmotion == nil && ($0.end - max($0.start, audioOffset)) >= 0.8
                    }
                guard !segmentsToScan.isEmpty else { continue }
                // Never share the GPU with FLUX or an Ambient finalize (28× slowdown); use the
                // Neural Engine when the Mac is idle and off-ANE only while dictation / a live
                // meeting needs it. Re-decided every few turns.
                var annotated: [MeetingSegment] = []
                var gaveUp = false
                var start = 0
                while start < segmentsToScan.count {
                    var decision = MoodScanScheduler.currentDecision()
                    let yieldStarted = Date()
                    while decision == .yield {
                        if Date().timeIntervalSince(yieldStarted) > MoodScanScheduler.maxYieldSeconds {
                            gaveUp = true
                            break
                        }
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        decision = MoodScanScheduler.currentDecision()
                    }
                    if gaveUp { break }
                    let end = min(segmentsToScan.count, start + MoodScanScheduler.turnsPerChunk)
                    let chunk = Array(segmentsToScan[start..<end])
                    let analyzer = decision == .neuralEngine ? MeetingEmotionAnalyzer.shared : MeetingEmotionAnalyzer.offANE
                    annotated += await analyzer.annotate(
                        segments: chunk, mic: mic, sys: sys, audioStartOffset: audioOffset)
                    start = end
                }
                if gaveUp {
                    Log.info("mood-scan: GPU / Ambient worker stayed busy; resuming on the next scan")
                    break
                }
                guard !MeetingStore.isSessionLocked(item.dir),
                      let latest = MeetingStore.loadTranscript(in: item.dir)
                else { continue }
                // Reload right before saving and merge ONLY mood fields, so renames, pins, titles,
                // and bookmarks made while SenseVoice ran are never overwritten. Always stamp
                // moodScanVersion even when SenseVoice leaves ambiguous/quiet turns untagged.
                var merged = MeetingEmotionMerge.mergeMood(from: annotated, into: latest)
                merged.moodScanVersion = MeetingTranscriptDocument.currentMoodScanVersion
                if merged != latest {
                    try? MeetingStore.saveTranscript(merged, in: item.dir)
                }
            }
            await MeetingEmotionAnalyzer.offANE.evictNow()
            await MeetingEmotionAnalyzer.shared.evictNow()
            await MainActor.run { [weak self] in
                self?.vibeScanInProgress = false
                self?.vibeScanStatus = nil
                self?.meetingsRevision &+= 1
                self?.reloadMeetings()
            }
        }
    }

    func reloadMeetings(root: URL = MeetingStore.rootDirectory) {
        guard !skipDiskMeetingReload else { return }
        libraryLoadGeneration &+= 1
        let libraryGen = libraryLoadGeneration
        let activeId = activeMeetingId
        let finalizingIds = finalizingMeetingIds
        let currentSel = selectedMeetingId
        let selection = selectionGeneration
        let previousDoc = selectedMeetingDocument
        let previousSessions = meetingSessions
        let refreshingSelection = !loadingMeetingDetail

        meetingIOQueue.async { [weak self] in
            let sessions = MeetingStore.listSessions(
                root: root, activeSessionId: activeId,
                activeFinalizingIds: finalizingIds
            )
            let sessionsChanged = previousSessions != sessions
            let library = HomeLibrarySnapshot(sessions, excluding: activeId)
            let profiles = SpeakerVoiceprintStore.load(root: root)
            var counts: [String: Int] = [:]
            if !profiles.isEmpty {
                let profileKeys = Set(profiles.map { $0.name.lowercased() })
                for session in sessions where session.status == .completed && !session.isEncrypted {
                    let seen = Set(session.speakerNames.map { $0.lowercased() })
                    for key in seen where profileKeys.contains(key) {
                        counts[key, default: 0] += 1
                    }
                }
            }
            let doc: MeetingTranscriptDocument?
            let notes: String
            let liveSegs: [MeetingSegment]
            let moments: [MeetingMoment]
            let roomVoiceIDs: [VoiceprintSyncCard]
            if let currentSel, refreshingSelection {
                let dir = MeetingStore.sessionDirectory(id: currentSel, root: root)
                doc = MeetingStore.loadTranscript(in: dir)
                notes = MeetingStore.loadNotes(in: dir)
                liveSegs = doc == nil ? MeetingStore.readLiveSegments(in: dir) : []
                moments = MeetingStore.loadMoments(in: dir)
                roomVoiceIDs = doc?.collab != nil ? CollabRoomVoiceIDs.unsaved(in: dir, local: profiles) : []
            } else {
                doc = nil
                notes = ""
                liveSegs = []
                moments = []
                roomVoiceIDs = []
            }
            let documentChanged = previousDoc != doc
            let storageStats = MeetingRetentionManager.storageStats(sessions: sessions)
            DispatchQueue.main.async {
                guard let self, self.libraryLoadGeneration == libraryGen else { return }
                self.homeLibrary = library
                if sessionsChanged {
                    self.meetingSessions = sessions
                    self.meetingsRevision &+= 1
                }
                if storageStats != self.meetingStorageStats {
                    self.meetingStorageStats = storageStats
                }
                if profiles != self.speakerProfiles {
                    self.speakerProfiles = profiles
                }
                if counts != self.speakerMeetingCounts {
                    self.speakerMeetingCounts = counts
                }
                if refreshingSelection, self.selectionGeneration == selection, self.selectedMeetingId == currentSel {
                    if documentChanged { self.selectedMeetingDocument = doc }
                    self.selectedMeetingLiveSegments = liveSegs
                    if self.selectedMeetingMoments != moments {
                        self.selectedMeetingMoments = moments
                    }
                    if self.selectedMeetingRoomVoiceIDs != roomVoiceIDs {
                        self.selectedMeetingRoomVoiceIDs = roomVoiceIDs
                    }
                    if currentSel != nil && self.selectedMeetingNotes.isEmpty && !notes.isEmpty {
                        self.selectedMeetingNotes = notes
                    } else if currentSel == nil {
                        self.selectedMeetingNotes = ""
                    }
                }
            }
        }
    }

    func meetingsForSpeaker(named name: String, completion: @escaping ([MeetingSessionRecord]) -> Void) {
        meetingIOQueue.async {
            let records = MeetingStore.meetingsFeaturingSpeaker(named: name)
            DispatchQueue.main.async {
                completion(records)
            }
        }
    }

    func availableSpeakerEmbeddingCandidates(
        completion: @escaping ([MeetingStore.MeetingSpeakerEmbeddingCandidate]) -> Void
    ) {
        meetingIOQueue.async {
            let candidates = MeetingStore.availableSpeakerEmbeddingCandidates()
            DispatchQueue.main.async {
                completion(candidates)
            }
        }
    }

    /// Releases heavy transient caches (loaded full meeting transcript, decoded cover images,
    /// history cache) when the main window closes so menu-bar idle RAM stays minimal.
    func releaseWindowTransientCaches() {
        nearbyAmbientVoiceCheckTarget = nil
        libraryLoadGeneration &+= 1
        selectionGeneration &+= 1
        loadingMeetingDetail = false
        selectedMeetingDocument = nil
        selectedMeetingLiveSegments = []
        selectedMeetingNotes = ""
        selectedMeetingMoments = []
        selectedMeetingRoomVoiceIDs = []
        resetAgentPanelsForSelection(pendingDecision: selectedMeetingId != nil)
        meetingDetailCoverId = nil
        meetingDetailGeneratingCoverId = nil
        homeCoverManifest = nil
        homeCoverImage = nil
        homeCoverBackdrop = nil
        ambientCoverBackdrop = nil
        vibesCoverBackdrop = nil
        meetingDetailCoverBackdrop = nil
        homeCoverTask?.cancel()
        lastVibeReport = nil
        vibeTranscripts.clear()
        setHistory([])
        BlurredCoverBackdropCache.removeAll()
        LocalImageGenerator.clearDecodedImageCache()
    }

    func selectMeeting(id: String?) {
        // A library refresh must never cancel an explicit navigation (or vice versa).
        selectionGeneration &+= 1
        let gen = selectionGeneration
        let changed = selectedMeetingId != id
        selectedMeetingId = id
        loadingMeetingDetail = id != nil
        if changed {
            selectedMeetingDocument = nil
            selectedMeetingLiveSegments = []
            meetingNotesPaneOverride = nil
            resetAgentPanelsForSelection(pendingDecision: id != nil)
        }
        if id != nil {
            viewingLiveMeeting = false
            showingSpeakerProfiles = false
        }
        if changed || id == nil {
            selectedMeetingDocument = nil
            selectedMeetingLiveSegments = []
            selectedMeetingNotes = ""
            selectedMeetingMoments = []
            selectedMeetingRoomVoiceIDs = []
        }
        guard let id else { return }
        selectionQueue.async { [weak self] in
            let dir = MeetingStore.sessionDirectory(id: id)
            let doc = MeetingStore.loadTranscript(in: dir)
            let notes = MeetingStore.loadNotes(in: dir)
            let liveSegs = doc == nil ? MeetingStore.readLiveSegments(in: dir) : []
            let moments = MeetingStore.loadMoments(in: dir)
            let roomVoiceIDs = doc?.collab != nil
                ? CollabRoomVoiceIDs.unsaved(in: dir, local: SpeakerVoiceprintStore.load()) : []
            let surface = MeetingAgentPanelStore.loadSurface(in: dir)
            var panelState = MeetingAgentPanelStore.loadState(in: dir)
            if let surface { panelState.prune(against: surface) }
            DispatchQueue.main.async {
                guard let self, self.selectionGeneration == gen, self.selectedMeetingId == id else { return }
                self.loadingMeetingDetail = false
                self.selectedMeetingDocument = doc
                self.selectedMeetingLiveSegments = liveSegs
                self.selectedMeetingNotes = notes
                self.selectedMeetingMoments = moments
                self.selectedMeetingRoomVoiceIDs = roomVoiceIDs
                self.applyAgentPanels(meetingId: id, surface: surface, state: panelState)
            }
        }
    }

    /// M2 & M1: Merges streaming partial turns (during finalization) or host live-transcript catch-up
    /// segments into `selectedMeetingLiveSegments` in chronological order without duplicates.
    func appendFinalizingLiveSegments(_ segments: [MeetingSegment], for sessionId: String) {
        guard !segments.isEmpty, selectedMeetingId == sessionId, selectedMeetingDocument == nil else { return }
        var byId = Dictionary(selectedMeetingLiveSegments.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        for seg in segments {
            byId[seg.id] = seg
        }
        selectedMeetingLiveSegments = byId.values.sorted { a, b in
            if abs(a.start - b.start) > 1e-4 { return a.start < b.start }
            return a.id < b.id
        }
    }

    /// Q6: Immediately renders a freshly-saved finalized transcript while secondary post-processing
    /// (CED-Tiny, SenseVoice emotion tags, AAC archival) finishes in the background.
    func applyEarlyFinalizedTranscript(_ doc: MeetingTranscriptDocument) {
        guard selectedMeetingId == doc.id else { return }
        selectedMeetingDocument = doc
        selectedMeetingLiveSegments = []
    }

    // MARK: Agent panels

    private func resetAgentPanelsForSelection(pendingDecision: Bool) {
        selectedMeetingAgentSurface = nil
        selectedMeetingAgentPanelState = MeetingAgentPanelState()
        hasUnseenAgentPanelsUpdate = false
        initialAutoOpenForAgentPanels = false
        companionRailTab = .notes
        pendingCompanionRailDecision = pendingDecision
    }

    /// Applies panels read from disk (selection load or the live watcher). The first load after a
    /// selection change decides the rail layout; later changes never move the layout and only
    /// raise the quiet update dot when the panels are not already on screen.
    func applyAgentPanels(meetingId: String, surface: MeetingAgentSurface?, state: MeetingAgentPanelState) {
        guard meetingId == selectedMeetingId else { return }
        let previous = selectedMeetingAgentSurface?.renderablePanels ?? []
        let surfaceChanged = surface != selectedMeetingAgentSurface
        if surfaceChanged { selectedMeetingAgentSurface = surface }
        if state != selectedMeetingAgentPanelState { selectedMeetingAgentPanelState = state }
        if pendingCompanionRailDecision {
            decideCompanionRailOnSelection()
            return
        }
        let next = surface?.renderablePanels ?? []
        guard surfaceChanged, !next.isEmpty, next != previous else { return }
        if !showsSavedMeetingCompanionRail || companionRailTab == .notes {
            hasUnseenAgentPanelsUpdate = true
        }
    }

    private func decideCompanionRailOnSelection() {
        pendingCompanionRailDecision = false
        if selectedMeetingHasNotesOrMoments {
            // The user's own writing always outranks machine output.
            companionRailTab = .notes
            initialAutoOpenForAgentPanels = false
        } else if selectedMeetingHasAgentPanels {
            companionRailTab = .agent
            initialAutoOpenForAgentPanels = true
        } else {
            companionRailTab = .notes
            initialAutoOpenForAgentPanels = false
        }
    }

    func selectCompanionRailTab(_ tab: CompanionRailTab) {
        companionRailTab = tab
        if tab == .agent { hasUnseenAgentPanelsUpdate = false }
    }

    /// Opens the rail on the Agent tab (top-bar button or update dot).
    func showAgentPanels() {
        meetingNotesPaneOverride = true
        companionRailTab = .agent
        hasUnseenAgentPanelsUpdate = false
    }

    func toggleAgentChecklistItem(panelId: String, blockId: String, itemId: String) {
        guard let meetingId = selectedMeetingId, let surface = selectedMeetingAgentSurface,
              let panel = surface.panels.first(where: { $0.id == panelId })
        else { return }
        for case .checklist(let list) in panel.blocks where list.id == blockId {
            guard let item = list.items.first(where: { $0.id == itemId }) else { continue }
            let previous = selectedMeetingAgentPanelState.effectiveChecked(
                panelId: panelId, itemId: itemId, contentChecked: item.checked)
            selectedMeetingAgentPanelState.setChecked(
                !previous, panelId: panelId, itemId: itemId, contentChecked: item.checked)
            onToggleAgentChecklistItem?(meetingId, panelId, blockId, item, !previous, previous)
            return
        }
    }

    func toggleAgentPanelCollapsed(_ panelId: String) {
        guard let meetingId = selectedMeetingId else { return }
        let collapse = !selectedMeetingAgentPanelState.collapsedPanelIds.contains(panelId)
        let change: (inout MeetingAgentPanelState) -> Void = { state in
            state.collapsedPanelIds.removeAll { $0 == panelId }
            if collapse { state.collapsedPanelIds.append(panelId) }
        }
        change(&selectedMeetingAgentPanelState)
        onUpdateAgentPanelState?(meetingId, change)
    }

    /// Test/preview hook: injects hooks without touching `~/.config/yap/hooks.json`.
    func setPreviewHooks(_ snapshot: HookEngineSnapshot, testResults: [String: HookRunRecord] = [:]) {
        hooksSnapshot = snapshot
        hookTestResults = testResults
    }

    /// Seeds ambient moments, cues, open loops and live status for deterministic preview renders.
    func setPreviewAmbient(
        sessions: [MeetingSessionRecord],
        cues: [AmbientTimelineCue],
        loops: [AmbientOpenLoop],
        snapshot: AmbientRecordingController.Snapshot,
        timeline: AmbientTimelinePreview? = nil
    ) {
        skipDiskMeetingReload = true
        libraryLoadGeneration &+= 1
        selectionGeneration &+= 1
        loadingMeetingDetail = false
        homeLibrary = HomeLibrarySnapshot(sessions, excluding: activeMeetingId)
        meetingSessions = sessions
        ambientCues = cues
        openLoops = loops
        ambientSnapshot = snapshot
        ambientPreview = timeline
    }

    /// Populates an in-memory meeting document for deterministic UI preview tests.
    func setPreviewMeeting(
        doc: MeetingTranscriptDocument,
        notes: String,
        sessions: [MeetingSessionRecord] = [],
        moments: [MeetingMoment] = [],
        agentSurface: MeetingAgentSurface? = nil,
        panelState: MeetingAgentPanelState = MeetingAgentPanelState()
    ) {
        skipDiskMeetingReload = true
        libraryLoadGeneration &+= 1
        selectionGeneration &+= 1
        loadingMeetingDetail = false
        if !sessions.isEmpty {
            homeLibrary = HomeLibrarySnapshot(sessions, excluding: activeMeetingId)
            meetingSessions = sessions
        }
        selectedMeetingId = doc.id
        selectedMeetingDocument = doc
        selectedMeetingLiveSegments = []
        selectedMeetingNotes = notes
        selectedMeetingMoments = moments
        meetingNotesPaneOverride = nil
        viewingLiveMeeting = false
        showingSpeakerProfiles = false
        resetAgentPanelsForSelection(pendingDecision: true)
        applyAgentPanels(meetingId: doc.id, surface: agentSurface, state: panelState)
    }

    /// Regrouped every time, since "Today" moves on at midnight, but published only on a change.
    func setHistory(_ entries: [HistoryEntry], now: Date = Date()) {
        historyTask?.cancel()
        applyHistory(HistorySnapshot(entries, now: now))
        historyRevision &+= 1
    }

    private func applyHistory(_ snapshot: HistorySnapshot) {
        if snapshot.entries != historyEntries {
            historyFilters = snapshot.filters
            historyEntries = snapshot.entries
            modelMeasuredStats = snapshot.measured
        }
        if snapshot.days != historyDays {
            historyDays = snapshot.days
            stats = snapshot.stats
        }
    }

    private var systemChecksTask: Task<Void, Never>?

    func refreshSystemChecks() {
        systemChecksTask?.cancel()
        systemChecksTask = Task { @MainActor [weak self] in
            let (loginItem, fnFree) = await PageLoading.run { (LoginItem.isEnabled, SystemChecks.isFnKeyFree) }
            guard !Task.isCancelled, let self else { return }
            if loginItemEnabled != loginItem { loginItemEnabled = loginItem }
            if fnKeyFree != fnFree { fnKeyFree = fnFree }
        }
        modelCacheStamp &+= 1
    }

    func setLoginItem(_ enabled: Bool) {
        systemChecksTask?.cancel()
        let previous = loginItemEnabled
        if let error = LoginItem.setEnabled(enabled) {
            loginItemNote = error.localizedDescription
        } else {
            loginItemNote = nil
            if previous != enabled {
                undoManager.registerUndo(withTarget: self) { target in
                    target.setLoginItem(previous)
                }
                undoManager.setActionName("Start at Login")
            }
        }
        loginItemEnabled = LoginItem.isEnabled
    }

    static func diskEnhancementModelStates() -> [MeetingEnhancementModel: MeetingEnhancementModelState] {
        var out: [MeetingEnhancementModel: MeetingEnhancementModelState] = [:]
        for model in MeetingEnhancementModel.allCases {
            out[model] = model.isCached ? .ready : .notDownloaded
        }
        return out
    }

    func enhancementModelState(_ model: MeetingEnhancementModel) -> MeetingEnhancementModelState {
        enhancementModels[model] ?? .notDownloaded
    }

    /// Sequentially downloads any uncached meeting enhancement models (SenseVoice, LocalVQE, CAM++)
    /// during setup/startup so they are already ready when the user opens Settings → Meetings.
    func downloadAllEnhancementModelsIfNeeded() {
        let missing = MeetingEnhancementModel.allCases.filter {
            let state = enhancementModelState($0)
            return !state.isReady && !state.isDownloading && !$0.isCached
        }
        guard !missing.isEmpty else { return }
        for model in missing {
            enhancementModels[model] = .downloading(0)
        }
        let sink = EnhancementModelStateSink(store: self)
        Task.detached(priority: .utility) {
            for model in missing {
                if model.isCached {
                    sink.post(model, .ready)
                    continue
                }
                do {
                    try await model.download { fraction in
                        sink.post(model, .downloading(fraction), onlyWhileDownloading: true)
                    }
                    sink.post(model, model.isCached ? .ready : .failed("Download incomplete"))
                    Log.info("setup: downloaded \(model.displayName) meeting model")
                } catch {
                    Log.info("setup: \(model.displayName) download failed: \(error.localizedDescription)")
                    sink.post(model, .failed(error.localizedDescription))
                }
            }
        }
    }

    /// One-click download for an optional meeting model; progress and errors show inline.
    func downloadEnhancementModel(_ model: MeetingEnhancementModel) {
        let current = enhancementModelState(model)
        guard !current.isDownloading, !current.isReady else { return }
        enhancementModels[model] = .downloading(0)
        let sink = EnhancementModelStateSink(store: self)
        Task.detached(priority: .utility) {
            do {
                try await model.download { fraction in sink.post(model, .downloading(fraction), onlyWhileDownloading: true) }
                sink.post(model, model.isCached ? .ready : .failed("Download incomplete"))
            } catch {
                Log.info("settings: \(model.displayName) download failed: \(error.localizedDescription)")
                sink.post(model, .failed(error.localizedDescription))
            }
        }
    }

    func updateConfig(_ mutate: (inout Config) -> Void) {
        let previous = config
        var next = config
        mutate(&next)
        guard next != previous else { return }
        applyConfigWithUndo(next, previous: previous)
    }

    private func applyConfigWithUndo(_ next: Config, previous: Config) {
        undoManager.registerUndo(withTarget: self) { target in
            target.applyConfigWithUndo(previous, previous: next)
        }
        undoManager.setActionName("Settings Change")
        config = next
        onApplyConfig?(next)
    }

    func selectModel(_ model: ModelID) {
        let previous = ModelID(rawValue: config.model)
        guard previous != model else { return }
        if let previous {
            undoManager.registerUndo(withTarget: self) { target in
                target.selectModel(previous)
            }
            undoManager.setActionName("Switch Model")
        }
        onSelectModel?(model)
    }

    func setHomeStatsStyle(_ style: HomeStatsStyle) {
        let previous = homeStatsStyle
        guard previous != style else { return }
        undoManager.registerUndo(withTarget: self) { target in
            target.setHomeStatsStyle(previous)
        }
        undoManager.setActionName("Home Summary Style")
        homeStatsStyle = style
        UserDefaults.standard.set(style.rawValue, forKey: HomeStatsStyle.storageKey)
    }

    func setShowsHomeStats(_ shown: Bool) {
        let previous = showsHomeStats
        guard previous != shown else { return }
        undoManager.registerUndo(withTarget: self) { target in
            target.setShowsHomeStats(previous)
        }
        undoManager.setActionName(shown ? "Show Today’s Summary" : "Hide Today’s Summary")
        showsHomeStats = shown
        UserDefaults.standard.set(shown, forKey: HomeStatsStyle.visibilityKey)
    }

    func setVibeLayoutStyle(_ style: VibeLayoutStyle) {
        let previous = vibeLayoutStyle
        guard previous != style else { return }
        undoManager.registerUndo(withTarget: self) { target in
            target.setVibeLayoutStyle(previous)
        }
        undoManager.setActionName("Vibes Layout Style")
        vibeLayoutStyle = style
        UserDefaults.standard.set(style.rawValue, forKey: VibeLayoutStyle.storageKey)
    }

    /// The banner under the top bar: shown while a release is on offer or on its way in, unless
    /// it was closed for that release.
    var showsUpdateBanner: Bool {
        guard let release = updateStatus.availableRelease else { return false }
        return release.tagName != dismissedUpdateTag
    }

    func dismissUpdateBanner() {
        withAnimation(.easeOut(duration: 0.18)) {
            dismissedUpdateTag = updateStatus.availableRelease?.tagName
        }
    }

    var pendingSettingsSection: String? { focusUpdatesPending ? "updates" : focusSettingsAnchor }

    func prepareSettingsNavigation(search: inout String) -> String? {
        guard let target = pendingSettingsSection else { return nil }
        // A retained search can exclude the requested section from the Form entirely.
        search = ""
        if let category = SettingsCategory.forAnchor(target), selectedSettingsCategory != category {
            selectedSettingsCategory = category
        }
        return target
    }

    /// Shows the Updates section of Settings, banner and all.
    func revealUpdates() {
        dismissedUpdateTag = nil
        selectedSettingsCategory = .general
        selectedTab = .settings
        focusUpdatesPending = true
    }

    func clearHistory(at url: URL = Paths.history) {
        History.clear(at: url)
        setHistory(History.entries(limit: 200, from: url))
    }

    var usesFnKey: Bool {
        config.hotkeys.contains { hotkey in
            let parts = hotkey.lowercased().split(separator: "+")
            return parts.contains("fn") || parts.contains("globe")
        }
    }

    var canAddHotkey: Bool { config.hotkeys.count < Config.maxHotkeys }

    var meetingHotkeyDisplay: String? {
        guard let raw = config.meetingHotkey?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return (try? HotkeySpec.parse(raw))?.displayName ?? raw
    }

    var readClipboardHotkeyDisplay: String? {
        guard let raw = config.readClipboardHotkey?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return (try? HotkeySpec.parse(raw))?.displayName ?? raw
    }

    func setMeetingHotkey(_ spec: String) {
        let trimmed = spec.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearMeetingHotkey()
            return
        }
        do {
            let parsed = try HotkeySpec.parse(trimmed)
            if config.hotkeys.contains(where: { HotkeySpec.same($0, parsed.description) }) {
                hotkeyError = "\(parsed.displayName) is already used for dictation. Pick a different meeting shortcut."
                return
            }
            if let existingRead = config.readClipboardHotkey, HotkeySpec.same(existingRead, parsed.description) {
                hotkeyError = "\(parsed.displayName) is already used to read the clipboard. Pick a different shortcut."
                return
            }
            if let conflict = auxHotkeyConflict(parsed.description, ignoring: \.meetingHotkey) {
                hotkeyError = "\(parsed.displayName) is already used for \(conflict). Pick a different shortcut."
                return
            }
            hotkeyError = nil
            updateConfig { $0.meetingHotkey = parsed.description }
        } catch {
            hotkeyError = "\(error)"
        }
    }

    func clearMeetingHotkey() {
        hotkeyError = nil
        updateConfig { $0.meetingHotkey = nil }
    }

    func setReadClipboardHotkey(_ spec: String) {
        let trimmed = spec.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearReadClipboardHotkey()
            return
        }
        do {
            let parsed = try HotkeySpec.parse(trimmed)
            if config.hotkeys.contains(where: { HotkeySpec.same($0, parsed.description) }) {
                hotkeyError = "\(parsed.displayName) is already used for dictation. Pick a different narration shortcut."
                return
            }
            if let existingMeeting = config.meetingHotkey, HotkeySpec.same(existingMeeting, parsed.description) {
                hotkeyError = "\(parsed.displayName) is already used for meetings. Pick a different shortcut."
                return
            }
            if let conflict = auxHotkeyConflict(parsed.description, ignoring: \.readClipboardHotkey) {
                hotkeyError = "\(parsed.displayName) is already used for \(conflict). Pick a different shortcut."
                return
            }
            hotkeyError = nil
            updateConfig { $0.readClipboardHotkey = parsed.description }
        } catch {
            hotkeyError = "\(error)"
        }
    }

    func clearReadClipboardHotkey() {
        hotkeyError = nil
        updateConfig { $0.readClipboardHotkey = nil }
    }

    var meetingBookmarkHotkeyDisplay: String? { Self.optionalHotkeyDisplay(config.meetingBookmarkHotkey) }
    var meetingNoteHotkeyDisplay: String? { Self.optionalHotkeyDisplay(config.meetingNoteHotkey) }
    var speakImageHotkeyDisplay: String? { Self.optionalHotkeyDisplay(config.speakImageHotkey) }
    var recapHotkeyDisplay: String? { Self.optionalHotkeyDisplay(config.recapHotkey) }

    func setRecapHotkey(_ spec: String) {
        let trimmed = spec.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearRecapHotkey()
            return
        }
        do {
            let parsed = try HotkeySpec.parse(trimmed)
            if config.hotkeys.contains(where: { HotkeySpec.same($0, parsed.description) }) {
                hotkeyError = "\(parsed.displayName) is already used for dictation. Pick a different shortcut."
                return
            }
            if let conflict = auxHotkeyConflict(parsed.description, ignoring: \.recapHotkey) {
                hotkeyError = "\(parsed.displayName) is already used for \(conflict). Pick a different shortcut."
                return
            }
            hotkeyError = nil
            updateConfig { $0.recapHotkey = parsed.description }
        } catch {
            hotkeyError = "\(error)"
        }
    }

    func clearRecapHotkey() {
        hotkeyError = nil
        updateConfig { $0.recapHotkey = nil }
    }

    func setRecapWindowMinutes(_ minutes: Int) {
        let clamped = Config.clampedRecapWindowMinutes(minutes)
        guard config.recapWindowMinutes != clamped else { return }
        updateConfig { $0.recapWindowMinutes = clamped }
    }

    func setSpeakImageHotkey(_ spec: String) {
        let trimmed = spec.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearSpeakImageHotkey()
            return
        }
        do {
            let parsed = try HotkeySpec.parse(trimmed)
            if config.hotkeys.contains(where: { HotkeySpec.same($0, parsed.description) }) {
                hotkeyError = "\(parsed.displayName) is already used for dictation. Pick a different shortcut."
                return
            }
            if let conflict = auxHotkeyConflict(parsed.description, ignoring: \.speakImageHotkey) {
                hotkeyError = "\(parsed.displayName) is already used for \(conflict). Pick a different shortcut."
                return
            }
            hotkeyError = nil
            updateConfig { $0.speakImageHotkey = parsed.description }
        } catch {
            hotkeyError = "\(error)"
        }
    }

    func clearSpeakImageHotkey() {
        hotkeyError = nil
        updateConfig { $0.speakImageHotkey = nil }
    }

    private static func optionalHotkeyDisplay(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        return (try? HotkeySpec.parse(raw))?.displayName ?? raw
    }

    /// The other single-action shortcut already using exactly `spec` (same keys and tap count).
    /// `1×` and `2×` on one key are allowed to coexist.
    func auxHotkeyConflict(_ spec: String, ignoring field: WritableKeyPath<Config, String?>) -> String? {
        Self.auxHotkeyConflict(spec, in: config, ignoring: field)
    }

    static func auxHotkeyConflict(
        _ spec: String,
        in config: Config,
        ignoring field: WritableKeyPath<Config, String?>? = nil
    ) -> String? {
        let named: [(WritableKeyPath<Config, String?>, String)] = [
            (\.meetingHotkey, "the meeting toggle"),
            (\.readClipboardHotkey, "reading the clipboard"),
            (\.meetingBookmarkHotkey, "instant bookmarks"),
            (\.meetingNoteHotkey, "bookmark + note"),
            (\.speakImageHotkey, "Speak-an-Image"),
            (\.recapHotkey, "Quick Catch-Up"),
        ]
        for (key, label) in named where key != field {
            if let existing = config[keyPath: key], HotkeySpec.same(existing, spec) { return label }
        }
        return nil
    }

    /// Sets the Instant Bookmark (`note == false`) or Bookmark + Note shortcut.
    func setMeetingMomentHotkey(_ spec: String, note: Bool) {
        let field: WritableKeyPath<Config, String?> = note ? \.meetingNoteHotkey : \.meetingBookmarkHotkey
        let trimmed = spec.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearMeetingMomentHotkey(note: note)
            return
        }
        do {
            let parsed = try HotkeySpec.parse(trimmed)
            if config.hotkeys.contains(where: { HotkeySpec.same($0, parsed.description) }) {
                hotkeyError = "\(parsed.displayName) is already used for dictation. Pick a different bookmark shortcut."
                return
            }
            if let conflict = auxHotkeyConflict(parsed.description, ignoring: field) {
                hotkeyError = "\(parsed.displayName) is already used for \(conflict). Pick a different shortcut."
                return
            }
            hotkeyError = nil
            updateConfig { $0[keyPath: field] = parsed.description }
        } catch {
            hotkeyError = "\(error)"
        }
    }

    func clearMeetingMomentHotkey(note: Bool) {
        hotkeyError = nil
        updateConfig { config in
            if note { config.meetingNoteHotkey = nil } else { config.meetingBookmarkHotkey = nil }
        }
    }

    func hasHotkey(_ spec: String) -> Bool {
        config.hotkeys.contains { HotkeySpec.same($0, spec) }
    }

    /// Puts a recorded hotkey in slot `index`, or adds it when `index` is nil.
    /// A hotkey that is already in another slot moves rather than appearing twice.
    func setHotkey(_ spec: String, at index: Int?) {
        updateConfig { config in
            var hotkeys = config.hotkeys
            if let index, hotkeys.indices.contains(index) {
                hotkeys[index] = spec
                hotkeys = hotkeys.enumerated()
                    .filter { $0.offset == index || !HotkeySpec.same($0.element, spec) }
                    .map(\.element)
            } else if !hotkeys.contains(where: { HotkeySpec.same($0, spec) }) && hotkeys.count < Config.maxHotkeys {
                hotkeys.append(spec)
            }
            config.hotkeys = hotkeys
        }
    }

    /// Removes a hotkey; the last one always stays.
    func removeHotkey(at index: Int) {
        updateConfig { config in
            var hotkeys = config.hotkeys
            guard hotkeys.count > 1, hotkeys.indices.contains(index) else { return }
            hotkeys.remove(at: index)
            config.hotkeys = hotkeys
        }
    }

    /// A preset chip adds its hotkey, or removes it when it is already there.
    func toggleHotkey(_ spec: String) {
        if let index = config.hotkeys.firstIndex(where: { HotkeySpec.same($0, spec) }) {
            removeHotkey(at: index)
        } else {
            setHotkey(spec, at: nil)
        }
    }

    /// macOS is set to do something else with fn, which would fire alongside Yap.
    var fnKeyConflict: Bool { usesFnKey && !fnKeyFree }

    var needsPermission: Bool {
        !state.accessibility || state.microphone != "granted" || fnKeyConflict
    }

    /// True when the window is focused on a live or saved meeting page, so the global tab bar
    /// steps aside and the meeting workspace fills the entire window from the traffic lights down.
    var isInMeetingFocusWorkspace: Bool {
        guard selectedTab == .home, !showingSpeakerProfiles else { return false }
        return (isRecordingMeeting && viewingLiveMeeting) || selectedMeetingId != nil
    }
}

struct LastDictation: Equatable {
    let text: String
    let at: Date
}

struct HistorySnapshot {
    struct FilterSummary {
        var moodCounts: [MeetingEmotion: Int] = [:]
        var notMeCount = 0
        var hasAnyMood = false
    }

    private(set) var filters = FilterSummary()
    let entries: [HistoryEntry]
    let days: [HistoryDay]
    let measured: [String: ModelMeasuredStats]
    let stats: DictationStats

    init(_ entries: [HistoryEntry], now: Date = Date()) {
        self.entries = entries
        days = HistoryDay.group(entries, now: now)
        measured = ModelMeasuredStats.compute(from: entries)
        stats = DictationStats(days: days)
        for entry in entries {
            if !entry.isByMe { filters.notMeCount += 1 }
            if let emotion = entry.parsedEmotion {
                filters.hasAnyMood = true
                if entry.isByMe { filters.moodCounts[emotion, default: 0] += 1 }
            }
        }
    }
}

/// One dictation with its date already parsed.
struct HistoryItem: Identifiable, Equatable {
    let entry: HistoryEntry
    let date: Date?
    let time: String
    /// The time for today's dictations and the date for older ones.
    let stamp: String
    let wordCount: Int

    var id: String { entry.id }
}

struct HistoryDay: Identifiable, Equatable {
    let title: String
    var items: [HistoryItem]
    var dayKey: String? = nil

    var id: String { title }

    /// Groups entries (newest first) under "Today", "Yesterday" and then dated headings.
    static func group(_ entries: [HistoryEntry], now: Date = Date(), calendar: Calendar = .current) -> [HistoryDay] {
        var days: [HistoryDay] = []
        for entry in entries {
            let date = entry.date
            let title = date.map { Self.title(for: $0, now: now, calendar: calendar) } ?? "Earlier"
            let dayKey = date.map { HomeDayCoverEvolution.dayKey(for: $0, calendar: calendar) }
            let time = date?.formatted(date: .omitted, time: .shortened) ?? ""
            let stamp = title == "Today" ? time : date?.formatted(.dateTime.month(.abbreviated).day()) ?? ""
            let item = HistoryItem(entry: entry, date: date, time: time, stamp: stamp,
                                   wordCount: entry.text.split(whereSeparator: \.isWhitespace).count)
            if days.last?.title == title {
                days[days.count - 1].items.append(item)
            } else {
                days.append(HistoryDay(title: title, items: [item], dayKey: dayKey))
            }
        }
        return days
    }

    private static func title(for date: Date, now: Date, calendar: Calendar) -> String {
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)
        ).day ?? 0
        if days == 0 { return "Today" }
        if days == 1 { return "Yesterday" }
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            return date.formatted(.dateTime.weekday(.wide).month(.wide).day())
        }
        return date.formatted(.dateTime.month(.wide).day().year())
    }
}

/// The numbers on Home: today's dictations, or the recent ones on a day without any.
struct DictationStats: Equatable {
    var title = "Today"
    var dictations = 0
    var words = 0
    var averageMs: Int?

    init() {}

    init(days: [HistoryDay]) {
        let today = days.first { $0.title == "Today" }?.items ?? []
        let items = today.isEmpty ? days.flatMap(\.items) : today
        title = today.isEmpty ? "Recently" : "Today"
        dictations = items.count
        words = items.reduce(0) { $0 + $1.wordCount }
        let timings = items.compactMap(\.entry.transcribeMs)
        averageMs = timings.isEmpty ? nil : Int((timings.reduce(0, +) / Double(timings.count)).rounded())
    }
}

/// Where the top bar sits, measured from the real title bar so everything in it shares the
/// traffic lights' centre line on every macOS version.
struct WindowChrome: Equatable {
    var barHeight: CGFloat = 40
    /// Where content may begin, to the right of the traffic lights.
    var leadingInset: CGFloat = 80

    static func measure(_ window: NSWindow) -> WindowChrome {
        guard let close = window.standardWindowButton(.closeButton),
            let zoom = window.standardWindowButton(.zoomButton)
        else { return WindowChrome() }
        let closeFrame = close.convert(close.bounds, to: nil)
        let zoomFrame = zoom.convert(zoom.bounds, to: nil)
        let centre = window.frame.height - closeFrame.midY
        guard centre > 8, centre < 40 else { return WindowChrome() }
        return WindowChrome(barHeight: (centre * 2).rounded(), leadingInset: zoomFrame.maxX + 10)
    }
}

/// Hosts the frameless, vibrant native macOS `Yap` window.
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let store: AppStore
    private let onVisibilityChange: (Bool) -> Void

    init(store: AppStore, onVisibilityChange: @escaping (Bool) -> Void) {
        self.store = store
        self.onVisibilityChange = onVisibilityChange
    }

    var isVisible: Bool { window?.isVisible == true }

    func show(tab: AppStore.Tab? = nil) {
        if let tab { store.selectedTab = tab }
        store.refreshSystemChecks()
        store.reloadHistory()
        store.reloadMeetings()

        if let window {
            onVisibilityChange(true)
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            syncWindowVisibilityState()
            return
        }

        let window = Self.makeWindow()
        let hosting = NSHostingController(
            rootView: MainWindowView(store: store, chrome: WindowChrome.measure(window)))
        // Prevent SwiftUI from locking the window's height or extending scroll views (like Form)
        // upward into the transparent title bar over the tab switcher.
        hosting.sizingOptions = []
        hosting.safeAreaRegions = []
        window.contentViewController = hosting
        window.contentMinSize = NSSize(width: 580, height: 340)
        window.contentMaxSize = NSSize(width: 1280, height: 900)
        window.setContentSize(Self.defaultSize)
        window.isReleasedWhenClosed = false
        window.delegate = self
        if !window.setFrameUsingName("YapWindowV4") {
            window.center()
        }
        window.setFrameAutosaveName("YapWindowV4")
        self.window = window

        onVisibilityChange(true)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        syncWindowVisibilityState()
    }

    static let defaultSize = NSSize(width: 680, height: 400)

    /// The bare window: glass all the way to the edges, with the traffic lights over it.
    static func makeWindow() -> NSWindow {
        let window = YapMainWindow(
            contentRect: NSRect(origin: .zero, size: defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = "Yap"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        // An empty compact toolbar is the native way to a taller title bar: macOS itself then
        // centres the traffic lights in it, and the top bar is measured to match.
        window.toolbar = NSToolbar(identifier: "YapWindow")
        window.toolbarStyle = .unifiedCompact
        window.isMovableByWindowBackground = true
        window.isOpaque = false
        window.backgroundColor = .clear
        // The green button zooms; a full-screen window would only stretch a compact layout.
        window.collectionBehavior.insert(.fullScreenNone)
        window.layoutIfNeeded()
        return window
    }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        store.undoManager
    }

    private func syncWindowVisibilityState() {
        guard let w = window else {
            if store.isMainWindowVisibleOnScreen { store.isMainWindowVisibleOnScreen = false }
            if store.isMainWindowKey { store.isMainWindowKey = false }
            return
        }
        let isOccluded = !w.occlusionState.contains(.visible)
        let next = WindowAnimationGate.windowState(
            isVisible: w.isVisible,
            isMiniaturized: w.isMiniaturized,
            isOccluded: isOccluded,
            isKeyWindow: w.isKeyWindow
        )
        if store.isMainWindowVisibleOnScreen != next.isOnScreen {
            store.isMainWindowVisibleOnScreen = next.isOnScreen
        }
        if store.isMainWindowKey != next.isKey {
            store.isMainWindowKey = next.isKey
        }
    }

    func windowWillClose(_ notification: Notification) {
        onVisibilityChange(false)
        // Release SwiftUI hosting tree, layers, transcript, and image caches while Yap runs in the menu bar.
        if let closing = window {
            closing.delegate = nil
            closing.contentViewController = nil
            window = nil
        }
        syncWindowVisibilityState()
        store.releaseWindowTransientCaches()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        syncWindowVisibilityState()
        store.refreshSystemChecks()
        store.reloadHistory()
        store.reloadMeetings()
    }

    func windowDidResignKey(_ notification: Notification) {
        syncWindowVisibilityState()
    }

    func windowDidMiniaturize(_ notification: Notification) {
        syncWindowVisibilityState()
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        syncWindowVisibilityState()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        syncWindowVisibilityState()
    }
}

/// Main window subclass that routes ⌘Z / ⇧⌘Z to `AppStore.undoManager` whenever a text field
/// isn't actively handling its own field-editor undo stack.
private final class YapMainWindow: NSWindow {
    @objc func undo(_ sender: Any?) {
        undoManager?.undo()
    }

    @objc func redo(_ sender: Any?) {
        undoManager?.redo()
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(undo(_:)) {
            guard let um = undoManager else { return false }
            if let menuItem = item as? NSMenuItem {
                menuItem.title = um.canUndo ? um.undoMenuItemTitle : "Undo"
            }
            return um.canUndo
        }
        if item.action == #selector(redo(_:)) {
            guard let um = undoManager else { return false }
            if let menuItem = item as? NSMenuItem {
                menuItem.title = um.canRedo ? um.redoMenuItemTitle : "Redo"
            }
            return um.canRedo
        }
        return super.validateUserInterfaceItem(item)
    }
}

// MARK: - Materials and tokens

private struct VisualEffectSurface: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        if nsView.material != material { nsView.material = material }
        if nsView.blendingMode != blendingMode { nsView.blendingMode = blendingMode }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSVisualEffectView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

/// Charcoal glass in dark mode, warm paper in light mode. Everything else is a tint of
/// white or black laid over that, so the vibrancy keeps showing through.
enum Surface {
    static func windowTint(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(white: 0.135).opacity(0.72) : Palette.paper(.light).opacity(0.88)
    }

    /// The recessed pane on the right.
    static func stage(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.05) : Color.black.opacity(0.035)
    }

    /// The little windows that sit on the stage.
    static func card(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(white: 0.115) : Color(white: 0.995)
    }

    static func control(_ scheme: ColorScheme, hovering: Bool = false, pressed: Bool = false) -> Color {
        if scheme == .dark { return Color.white.opacity(pressed ? 0.18 : hovering ? 0.14 : 0.1) }
        return pressed ? Color(white: 0.9) : Color.white.opacity(hovering ? 1 : 0.8)
    }

    /// A hover wash for rows and quiet buttons.
    static func wash(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.05)
    }

    static func hairline(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.1)
    }

    static func faintHairline(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.06)
    }

    /// The silver sheen on headlines, falling away toward the lower right.
    static func display(_ scheme: ColorScheme) -> LinearGradient {
        let ink: Color = scheme == .dark ? .white : .black
        return LinearGradient(
            colors: [ink.opacity(scheme == .dark ? 0.98 : 0.9), ink.opacity(scheme == .dark ? 0.6 : 0.56)],
            startPoint: UnitPoint(x: 0.25, y: 0), endPoint: UnitPoint(x: 0.85, y: 1))
    }
}

// MARK: - The caret

/// Fades whatever it wraps in and out like a text caret. Holds steady when the window is not
/// key, occluded, hidden in an inactive tab, or when Reduce Motion is on.
/// Uses a GPU-composited CoreAnimation opacity cycle (0% SwiftUI layout CPU) instead of a 30 Hz `TimelineView`.
private struct Blink<Content: View>: View {
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dim = false
    @ViewBuilder var content: Content

    var body: some View {
        TabVisibilityReader { isActiveTab, windowOnScreen in
            let shouldBlink = WindowAnimationGate.shouldAnimate(
                isActiveTab: isActiveTab,
                isWindowOnScreen: windowOnScreen,
                isWindowKey: activeState == .key,
                reduceMotion: reduceMotion
            )
            content
                .opacity(shouldBlink ? (dim ? 0.25 : 1.0) : 1.0)
                .onAppear { syncAnimation(active: shouldBlink) }
                .onChange(of: shouldBlink) { _, active in syncAnimation(active: active) }
                .onDisappear { syncAnimation(active: false) }
        }
    }

    private func syncAnimation(active: Bool) {
        var reset = Transaction(animation: nil)
        reset.disablesAnimations = true
        withTransaction(reset) { dim = false }
        if active {
            withAnimation(.easeInOut(duration: 0.55).repeatForever(autoreverses: true)) {
                dim = true
            }
        }
    }
}

private struct CaretMetrics {
    var width: CGFloat
    var height: CGFloat
    /// How far the caret hangs below the baseline.
    var drop: CGFloat
    var gap: CGFloat

    static let display = CaretMetrics(width: 3, height: 31, drop: 5.5, gap: 4)
    static let body = CaretMetrics(width: 1.5, height: 14, drop: 3, gap: 1.5)

    /// A template image, so it can sit inline at the end of a line of text.
    @MainActor var image: Image {
        let key = "\(width)x\(height)+\(gap)"
        if let cached = Self.cache[key] { return Image(nsImage: cached) }
        let (width, height, gap) = (width, height, gap)
        let image = NSImage(size: NSSize(width: width + gap, height: height), flipped: false) { _ in
            NSColor.black.setFill()
            let rect = NSRect(x: gap, y: 0, width: width, height: height)
            NSBezierPath(roundedRect: rect, xRadius: width / 2, yRadius: width / 2).fill()
            return true
        }
        image.isTemplate = true
        Self.cache[key] = image
        return Image(nsImage: image)
    }

    @MainActor private static var cache: [String: NSImage] = [:]
}

/// Text that ends in Yap's orange caret, wherever the last line happens to break.
private struct CaretText<Style: ShapeStyle>: View {
    let text: String
    let metrics: CaretMetrics
    let style: Style
    var caretColor: Color = Palette.accent

    var body: some View {
        let caret = Text(metrics.image.renderingMode(.template)).baselineOffset(-metrics.drop)
        // Two identical layouts: one draws the words, the other only the caret, so the caret
        // can blink on its own.
        ZStack {
            Text("\(Text(verbatim: text))\(caret.foregroundStyle(.clear))")
                .foregroundStyle(style)
            Blink {
                Text("\(Text(verbatim: text).foregroundStyle(.clear))\(caret.foregroundStyle(caretColor))")
            }
            .accessibilityHidden(true)
        }
    }
}

/// The caret on its own, in an empty field.
private struct CaretMark: View {
    var metrics = CaretMetrics.body

    var body: some View {
        Blink {
            Capsule().fill(Palette.accent).frame(width: metrics.width, height: metrics.height)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Controls

struct MatteButtonStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        MatteButtonBody(configuration: configuration, prominent: prominent)
    }
}

private struct MatteButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let prominent: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        let pressed = configuration.isPressed
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        configuration.label
            .font(.system(size: 12.5, weight: prominent ? .semibold : .medium))
            // Ink on orange: white on this orange is too faint to read at this size.
            .foregroundStyle(prominent ? Palette.ink(.light) : Color.primary.opacity(0.92))
            .lineLimit(1)
            .padding(.horizontal, 13)
            .frame(height: 26)
            .background {
                if prominent {
                    shape.fill(Palette.accent)
                        .overlay(shape.fill(Color.white.opacity(pressed ? 0 : hovering ? 0.14 : 0)))
                        .overlay(shape.fill(Color.black.opacity(pressed ? 0.12 : 0)))
                } else {
                    shape.fill(Surface.control(scheme, hovering: hovering, pressed: pressed))
                }
            }
            .overlay {
                // A lit top edge in dark mode, a soft outline in light mode.
                if scheme == .dark || prominent {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(prominent ? 0.4 : 0.16), Color.white.opacity(0.04)],
                            startPoint: .top, endPoint: .bottom), lineWidth: 0.5)
                } else {
                    shape.strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5)
                }
            }
            .shadow(color: .black.opacity(scheme == .dark ? 0.22 : 0.07), radius: 0.75, y: 0.5)
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(shape)
            .onHover { hovering = $0 && isEnabled }
            .animation(.easeOut(duration: 0.12), value: hovering)
            .animation(.easeOut(duration: 0.08), value: pressed)
    }
}

/// A key off the keyboard, for showing the hotkey.
private struct Keycap: View {
    let label: String
    var pressed = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5.5, style: .continuous)
        Text(label)
            .font(.system(size: 11.5, weight: .medium, design: .rounded))
            .foregroundStyle(Color.primary.opacity(0.9))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 7)
            .frame(minWidth: 24, minHeight: 21)
            .background(shape.fill(Surface.control(scheme, hovering: scheme == .dark)))
            .overlay(shape.strokeBorder(Surface.hairline(scheme), lineWidth: 0.5))
            // The lip of the key, which closes up when it is held.
            .shadow(color: .black.opacity(scheme == .dark ? 0.45 : 0.2), radius: 0, y: pressed ? 0 : 1)
            .offset(y: pressed ? 1 : 0)
            .animation(.easeOut(duration: 0.1), value: pressed)
    }
}

/// A quiet button with no chrome until the pointer is over it.
struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        QuietButtonBody(configuration: configuration)
    }
}

private struct QuietButtonBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        configuration.label
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(shape.fill(Surface.wash(scheme)).opacity(hovering || configuration.isPressed ? 1 : 0))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(shape)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// A small selectable chip, for the hotkey presets.
struct ChipButtonStyle: ButtonStyle {
    var selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        ChipBody(configuration: configuration, selected: selected)
    }
}

private struct ChipBody: View {
    let configuration: ButtonStyleConfiguration
    let selected: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5.5, style: .continuous)
        configuration.label
            .font(.system(size: 11.5, weight: .medium, design: .rounded))
            .foregroundStyle(selected ? Palette.accent : Color.primary.opacity(0.85))
            .padding(.horizontal, 7)
            .frame(minWidth: 24, minHeight: 21)
            .background(
                shape.fill(
                    selected
                        ? Palette.accent.opacity(scheme == .dark ? 0.2 : 0.14)
                        : Surface.control(scheme, hovering: hovering, pressed: configuration.isPressed)))
            .overlay(
                shape.strokeBorder(selected ? Palette.accent.opacity(0.55) : Surface.hairline(scheme), lineWidth: 0.5))
            // A selected chip that cannot be removed (the last hotkey) keeps its full colour.
            .opacity(isEnabled || selected ? 1 : 0.4)
            .contentShape(shape)
            .onHover { hovering = $0 && isEnabled }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

// MARK: - Window root

struct MainWindowView: View {
    @ObservedObject var store: AppStore
    let chrome: WindowChrome
    @Environment(\.colorScheme) private var scheme

    init(store: AppStore, chrome: WindowChrome = WindowChrome()) {
        self.store = store
        self.chrome = chrome
    }

    var body: some View {
        ZStack {
            VisualEffectSurface(material: .hudWindow, blendingMode: .behindWindow)
            Surface.windowTint(scheme)
            // Light falling on the top of the glass.
            LinearGradient(
                colors: [Color.white.opacity(scheme == .dark ? 0.04 : 0.3), .clear],
                startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.45)
            )
            .allowsHitTesting(false)

            // Full-bleed dimmed progressive-blur cover atmosphere behind titlebar + header (Home B1, Ambient & Vibes).
            if !store.showOnboarding {
                WindowCoverBackdropOverlay(
                    store: store,
                    tabSelection: store.tabSelection,
                    coverBackdrops: store.coverBackdrops
                )
            }

            if store.showOnboarding {
                OnboardingView(store: store)
                    .transition(.opacity)
            } else {
                VStack(spacing: 0) {
                    MainWindowTopChrome(
                        store: store,
                        tabSelection: store.tabSelection,
                        chrome: chrome
                    )
                    if store.showsUpdateBanner {
                        UpdateBanner(store: store)
                            .transition(.opacity.combined(with: .offset(y: -6)))
                    }
                    // Each tab runs in its own isolated NSHostingView with AppKit `isHidden = !isActive`:
                    // instant tab switching while hidden tabs skip layout and SwiftUI graph diffing.
                    IsolatedTabContainerHost(
                        store: store,
                        tabSelection: store.tabSelection,
                        chrome: chrome,
                        isWindowOnScreen: store.isMainWindowVisibleOnScreen,
                        colorScheme: scheme
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                }
                .animation(.easeOut(duration: 0.2), value: store.showsUpdateBanner)
                .transition(.opacity)
            }
        }
        .onAppear { store.refreshModelAvailability() }
        .onChange(of: store.config.localLLMModel) { _, _ in store.refreshModelAvailability() }
        .onReceive(NotificationCenter.default.publisher(for: LocalImageGenerator.modelStatusDidChangeNotification)) { _ in
            store.refreshModelAvailability()
        }
        .environment(\.yapWindowOnScreen, store.isMainWindowVisibleOnScreen)
        .ignoresSafeArea()
        .tint(Palette.accent)
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            store.reloadHistory()
        }
        .sheet(item: $store.nearbyAmbientVoiceCheckTarget) { request in
            NearbyAmbientVoiceCheckSheet(store: store, request: request)
        }
    }
}

private struct WindowCoverBackdropOverlay: View {
    @ObservedObject var store: AppStore
    @ObservedObject var tabSelection: AppStore.TabSelectionModel
    @ObservedObject var coverBackdrops: AppStore.CoverBackdropModel

    var body: some View {
        let _ = tabSelection.selectedTab
        let _ = coverBackdrops.homeCoverBackdrop
        let _ = coverBackdrops.ambientCoverBackdrop
        let _ = coverBackdrops.vibesCoverBackdrop
        if !store.isInMeetingFocusWorkspace, let backdrop = store.activeWindowCoverBackdrop {
            VStack(spacing: 0) {
                AppleMusicCoverBackdrop(
                    image: nil,
                    imagePath: backdrop.imagePath,
                    palette: backdrop.palette,
                    height: backdrop.height,
                    opacity: backdrop.opacity,
                    revision: backdrop.revision,
                    maskOpaqueStop: backdrop.maskOpaqueStop,
                    scrimStyle: backdrop.scrimStyle,
                    blurStyle: backdrop.blurStyle
                )
                Spacer(minLength: 0)
            }
            .allowsHitTesting(false)
        }
    }
}

private struct MainWindowTopChrome: View {
    @ObservedObject var store: AppStore
    @ObservedObject var tabSelection: AppStore.TabSelectionModel
    let chrome: WindowChrome

    var body: some View {
        let selectedTab = tabSelection.selectedTab
        let inMeetingFocus = store.isInMeetingFocusWorkspace
        VStack(spacing: 0) {
            if !inMeetingFocus {
                TopBar(
                    store: store,
                    tabSelection: tabSelection,
                    coverBackdrops: store.coverBackdrops,
                    chrome: chrome
                )
                if selectedTab.showsNearbyAmbientRail {
                    NearbyAmbientStatusRail(store: store)
                }
            }
        }
        // Both destinations own the same rail. Switching between them must not restart
        // the AWDL browser, including when Home's meeting subviews are replaced.
        .onChange(of: selectedTab.showsNearbyAmbientRail, initial: true) { _, active in
            store.onSetNearbyDemand?("meetings", active)
        }
        .onDisappear { store.onSetNearbyDemand?("meetings", false) }
        .animation(.easeOut(duration: 0.18), value: inMeetingFocus)
        .animation(.easeOut(duration: 0.18), value: store.nearbyAmbientRailHidden)
        .animation(.easeOut(duration: 0.18), value: store.nearbyAmbientListeners.isEmpty)
    }
}

private struct IsolatedTabContainerHost: View {
    let store: AppStore
    @ObservedObject var tabSelection: AppStore.TabSelectionModel
    let chrome: WindowChrome
    let isWindowOnScreen: Bool
    let colorScheme: ColorScheme

    var body: some View {
        IsolatedTabContainer(
            selectedTab: tabSelection.selectedTab,
            store: store,
            chrome: chrome,
            isWindowOnScreen: isWindowOnScreen,
            colorScheme: colorScheme
        )
    }
}

/// Appearance-only observable for each isolated tab host so `colorScheme` changes propagate cleanly
/// while tab activation / window occlusion stay on `TabVisibilityModel` (immutable environment reference).
private final class IsolatedTabAppearance: ObservableObject {
    @Published var colorScheme: ColorScheme

    init(colorScheme: ColorScheme) {
        self.colorScheme = colorScheme
    }
}

private struct IsolatedTabContent: View, Equatable {
    let tab: AppStore.Tab
    let store: AppStore
    let chrome: WindowChrome

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.tab == rhs.tab && lhs.store === rhs.store && lhs.chrome == rhs.chrome
    }

    var body: some View {
        switch tab {
        case .home:
            HomeView(store: store, chrome: chrome)
        case .vibes:
            VibeInsightsView(store: store)
        case .history:
            HistoryView(store: store)
        case .settings:
            SettingsView(store: store)
        case .ambient:
            AmbientTimelineView(store: store)
        }
    }
}

private struct IsolatedTabRootView: View {
    let tab: AppStore.Tab
    let store: AppStore
    let chrome: WindowChrome
    let visibility: TabVisibilityModel
    @ObservedObject var appearance: IsolatedTabAppearance

    var body: some View {
        IsolatedTabContent(tab: tab, store: store, chrome: chrome)
            .equatable()
            .environment(\.yapTabVisibility, visibility)
            .environment(\.colorScheme, appearance.colorScheme)
            .tint(Palette.accent)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// `NSHostingView` subclass that defers AppKit layout while hidden so background `AppStore` updates
/// never force synchronous SwiftUI layout on inactive tabs, while still allowing one deactivation
/// flush so idle-gating modifiers and Touch ID auto-relock run immediately.
private final class IsolatedTabHostingView<Content: View>: NSHostingView<Content> {
    var allowHiddenLayoutPass = false
    private var hasDeferredHiddenLayout = false

    override func layout() {
        if isHidden && !allowHiddenLayoutPass {
            hasDeferredHiddenLayout = true
            return
        }
        allowHiddenLayoutPass = false
        hasDeferredHiddenLayout = false
        super.layout()
    }

    func resumeFromHiddenIfNeeded() {
        if hasDeferredHiddenLayout {
            hasDeferredHiddenLayout = false
            needsLayout = true
        }
    }
}

private final class IsolatedTabContainerNSView: NSView {
    private struct TabEntry {
        let host: IsolatedTabHostingView<IsolatedTabRootView>
        let visibility: TabVisibilityModel
        let appearance: IsolatedTabAppearance
    }

    private var entries: [AppStore.Tab: TabEntry] = [:]
    private var activeTab: AppStore.Tab?

    override func layout() {
        super.layout()
        guard let activeTab, let entry = entries[activeTab], !entry.host.isHidden else { return }
        if entry.host.frame != bounds {
            entry.host.frame = bounds
            entry.host.layoutSubtreeIfNeeded()
        }
    }

    func sync(
        selectedTab: AppStore.Tab,
        store: AppStore,
        chrome: WindowChrome,
        isWindowOnScreen: Bool,
        colorScheme: ColorScheme
    ) {
        if entries[selectedTab] == nil {
            let visibility = TabVisibilityModel(
                isActive: true,
                isWindowOnScreen: isWindowOnScreen
            )
            let appearance = IsolatedTabAppearance(colorScheme: colorScheme)
            let root = IsolatedTabRootView(
                tab: selectedTab,
                store: store,
                chrome: chrome,
                visibility: visibility,
                appearance: appearance
            )
            let host = IsolatedTabHostingView(rootView: root)
            host.sizingOptions = []
            host.safeAreaRegions = []
            host.translatesAutoresizingMaskIntoConstraints = true
            host.autoresizingMask = []
            host.frame = bounds
            addSubview(host)
            entries[selectedTab] = TabEntry(host: host, visibility: visibility, appearance: appearance)
        }

        activeTab = selectedTab
        for (tab, entry) in entries {
            let isActive = (tab == selectedTab)
            let wasHidden = entry.host.isHidden
            if entry.visibility.isActive != isActive {
                entry.visibility.isActive = isActive
                if !isActive {
                    entry.host.allowHiddenLayoutPass = true
                }
            }
            if entry.visibility.isWindowOnScreen != isWindowOnScreen {
                entry.visibility.isWindowOnScreen = isWindowOnScreen
                if !isActive {
                    entry.host.allowHiddenLayoutPass = true
                }
            }
            if entry.appearance.colorScheme != colorScheme {
                entry.appearance.colorScheme = colorScheme
            }
            if entry.host.isHidden != !isActive {
                entry.host.isHidden = !isActive
            }
            if isActive {
                if wasHidden {
                    entry.host.resumeFromHiddenIfNeeded()
                }
                if entry.host.frame != bounds {
                    entry.host.frame = bounds
                }
            }
        }
    }
}

private struct IsolatedTabContainer: NSViewRepresentable {
    let selectedTab: AppStore.Tab
    let store: AppStore
    let chrome: WindowChrome
    let isWindowOnScreen: Bool
    let colorScheme: ColorScheme

    func makeNSView(context: Context) -> IsolatedTabContainerNSView {
        let view = IsolatedTabContainerNSView(frame: .zero)
        view.sync(
            selectedTab: selectedTab,
            store: store,
            chrome: chrome,
            isWindowOnScreen: isWindowOnScreen,
            colorScheme: colorScheme
        )
        return view
    }

    func updateNSView(_ nsView: IsolatedTabContainerNSView, context: Context) {
        nsView.sync(
            selectedTab: selectedTab,
            store: store,
            chrome: chrome,
            isWindowOnScreen: isWindowOnScreen,
            colorScheme: colorScheme
        )
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: IsolatedTabContainerNSView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

// MARK: - Top bar

private struct TopBar: View {
    @ObservedObject var store: AppStore
    @ObservedObject var tabSelection: AppStore.TabSelectionModel
    @ObservedObject var coverBackdrops: AppStore.CoverBackdropModel
    let chrome: WindowChrome
    @Environment(\.colorScheme) private var scheme
    @State private var showHomeCoverPopover = false
    @State private var hoveringHomeCoverTrigger = false
    @State private var showHomeHeaderLayoutPopover = false
    @State private var hoveringHomeHeaderLayout = false

    private var showsTransientStatus: Bool {
        store.isRecordingDictation || store.isTranscribing || store.config.paused
            || !store.state.modelReady || store.needsPermission || store.state.error != nil
    }

    private var ambientDotColor: Color {
        guard store.config.ambientEnabled else { return Color.secondary.opacity(0.35) }
        switch store.ambientSnapshot.phase {
        case .capturingEpisode: return Palette.accent
        case .idleListening: return .green
        case .privacyMuted, .pausedClamshell, .pausedForManualMeeting, .sleeping: return .orange
        case .finalizing: return Palette.accent.opacity(0.55)
        case .off: return Color.secondary.opacity(0.35)
        }
    }

    private var ambientTooltip: String {
        guard store.config.ambientEnabled else {
            if case .finalizing(let n) = store.ambientSnapshot.phase {
                return "Ambient is off · mic closed · finalizing \(n) clip\(n == 1 ? "" : "s")"
            }
            return "Always-on ambient listening (off). Turn on to keep a private timeline of conversations around you."
        }
        let route = store.ambientSnapshot.routeReason.isEmpty ? "" : " · \(store.ambientSnapshot.routeReason)"
        return "Always-on ambient listening: \(store.ambientSnapshot.phase.label)\(route)"
    }

    var body: some View {
        let selectedTab = tabSelection.selectedTab
        let _ = coverBackdrops.homeCoverBackdrop
        let _ = coverBackdrops.ambientCoverBackdrop
        let _ = coverBackdrops.vibesCoverBackdrop
        ZStack {
            HStack(spacing: 8) {
                Spacer(minLength: chrome.leadingInset)
                NearbyAmbientTitleBarChip(store: store)
                if showsTransientStatus {
                    StatusLabel(store: store)
                        .frame(maxWidth: 140, alignment: .trailing)
                }
                if store.showsHomeHeaderChrome {
                    HStack(spacing: 4) {
                        homeHeaderLayoutButton
                        if store.hasActiveHomeCover {
                            homeCoverTriggerButton
                        }
                    }
                }
            }
            .padding(.trailing, 14)

            // Option 4: Single continuous frosted rail (`Home · Vibes · History · Settings · Ambient [switch]`)
            // with matched-geometry sliding thumb across all five destinations.
            TabSwitcher(
                selection: $tabSelection.selectedTab,
                ambientEnabled: Binding(
                    get: { store.config.ambientEnabled },
                    set: { enabled in store.updateConfig { $0.ambientEnabled = enabled } }
                ),
                ambientSnapshot: store.ambientSnapshot,
                ambientDotColor: ambientDotColor,
                ambientTooltip: ambientTooltip
            )
        }
        .frame(height: chrome.barHeight)
        .onChange(of: store.showsHomeHeaderChrome) { _, visible in
            if !visible {
                showHomeCoverPopover = false
                showHomeHeaderLayoutPopover = false
            }
        }
        .zIndex(10)
        .overlay(alignment: .bottom) {
            // Only the scrolling tabs without a full-bleed cover backdrop need an edge to scroll under.
            Rectangle()
                .fill(Surface.faintHairline(scheme))
                .frame(height: 0.5)
                .opacity((selectedTab == .home || store.activeWindowCoverBackdrop != nil) ? 0 : 1)
                .animation(.easeOut(duration: 0.14), value: selectedTab)
                .animation(.easeOut(duration: 0.25), value: store.activeWindowCoverBackdrop != nil)
        }
    }

    /// Quiet icon-only `24×24` Home header layout switcher (`square.grid.2x2`) right next to the cover button.
    private var homeHeaderLayoutButton: some View {
        Button {
            showHomeHeaderLayoutPopover.toggle()
        } label: {
            Image(systemName: "square.grid.2x2")
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(
                    Color.primary.opacity(
                        (hoveringHomeHeaderLayout || showHomeHeaderLayoutPopover)
                            ? (scheme == .dark ? 0.88 : 0.82)
                            : (scheme == .dark ? 0.56 : 0.48)
                    )
                )
                .frame(width: 24, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(
                            (hoveringHomeHeaderLayout || showHomeHeaderLayoutPopover)
                                ? Color.primary.opacity(scheme == .dark ? 0.10 : 0.07)
                                : Color.clear
                        )
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hoveringHomeHeaderLayout = $0 }
        .help("Home header layout · \(store.showsHomeStats ? store.homeStatsStyle.title : "Hidden")")
        .accessibilityLabel("Home header layout")
        .popover(isPresented: $showHomeHeaderLayoutPopover, arrowEdge: .bottom) {
            HomeStatsLayoutSwitcherPopover(store: store) {
                showHomeHeaderLayoutPopover = false
            }
        }
    }

    /// Quiet `24×24` photo/art trigger in the empty right titlebar corner when Home has today's cover.
    private var homeCoverTriggerButton: some View {
        let activeAesthetic = store.config.homeCoverAesthetic
        return Button {
            showHomeCoverPopover.toggle()
        } label: {
            Image(systemName: "photo")
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(
                    Color.primary.opacity(
                        (hoveringHomeCoverTrigger || showHomeCoverPopover)
                            ? (scheme == .dark ? 0.88 : 0.82)
                            : (scheme == .dark ? 0.56 : 0.48)
                    )
                )
                .frame(width: 24, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(
                            (hoveringHomeCoverTrigger || showHomeCoverPopover)
                                ? Color.primary.opacity(scheme == .dark ? 0.10 : 0.07)
                                : Color.clear
                        )
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hoveringHomeCoverTrigger = $0 }
        .help("Today’s cover · \(activeAesthetic.displayName)")
        .popover(isPresented: $showHomeCoverPopover, arrowEdge: .bottom) {
            HomeCoverArtPopoverContent(store: store)
        }
    }
}

/// Computes cover caption and today's dictation metrics lazily only when the user actually opens
/// the Home cover popover, avoiding an O(N) history scan on every `TopBar` redraw.
private struct HomeCoverArtPopoverContent: View {
    @ObservedObject var store: AppStore

    var body: some View {
        let manifest = store.homeCoverManifest
        let activeVer = manifest?.currentEntry
        let versionNumber = activeVer?.version ?? 1
        let activeAesthetic = store.config.homeCoverAesthetic
        let caption: String = {
            if let existing = activeVer?.captionLine, !existing.isEmpty {
                return existing
            }
            let metrics = store.todayDictationMetrics()
            let hour = Calendar.current.component(.hour, from: Date())
            return HomeDayCoverEvolution.captionLine(
                wordsToday: max(metrics.wordsToday, activeVer?.wordsThen ?? 0),
                peakHour: metrics.peakHour,
                lastHourWords: metrics.lastHourWords,
                hour: hour
            )
        }()
        let versions: [CoverVersionEntry] = (manifest?.versions ?? []).map(\.asCoverVersionEntry)
        let eyebrow = "Today’s cover · version \(versionNumber) of the day"
        let saveName = "yap-home-\(manifest?.dayKey ?? HomeDayCoverEvolution.dayKey(for: Date()))-v\(versionNumber)"
        let fallbackColors: (Color, Color) = (
            Color(red: 0.11, green: 0.12, blue: 0.16),
            Color(red: 0.26, green: 0.18, blue: 0.22)
        )

        CoverArtPopover(
            image: store.homeCoverImage,
            fallbackColors: fallbackColors,
            captionLine: caption,
            accentColor: Palette.accent,
            suggestedSaveName: saveName,
            eyebrowLabel: eyebrow,
            versions: versions,
            activeVersion: activeVer?.version,
            versionDirectory: LocalImageGenerator.homeCoversDirectory,
            versionCountUnit: "words",
            aestheticLabel: activeAesthetic.displayName,
            onStepAesthetic: { delta in
                store.onStepHomeCoverAesthetic?(delta)
            },
            isRegenerating: store.isGeneratingHomeCover,
            showRegenerateButton: true,
            canRegenerate: store.imageModelAvailable,
            isLandscape: true,
            onSelectVersion: { entry in
                if let match = manifest?.versions.first(where: { $0.version == entry.version }) {
                    store.onSelectHomeCoverVersion?(match)
                }
            },
            onRegenerate: {
                store.onRegenerateHomeCover?()
            }
        )
    }
}

private struct StatusLabel: View {
    @ObservedObject var store: AppStore

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(store.isRecordingDictation ? Palette.accent : store.statusColor)
                .frame(width: 6, height: 6)
            Text(store.phaseLabel)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Status: \(store.phaseLabel)")
    }
}

private struct TabSwitcher: View {
    @Binding var selection: AppStore.Tab
    @Binding var ambientEnabled: Bool
    let ambientSnapshot: AmbientRecordingController.Snapshot
    let ambientDotColor: Color
    let ambientTooltip: String
    @Environment(\.colorScheme) private var scheme
    @Namespace private var thumb
    @State private var hovered: AppStore.Tab?

    private var activeThumb: some View {
        RoundedRectangle(cornerRadius: 5.5, style: .continuous)
            .fill(scheme == .dark ? Color.white.opacity(0.13) : Color.white)
            .overlay(
                RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                    .strokeBorder(Surface.faintHairline(scheme), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(scheme == .dark ? 0.25 : 0.1), radius: 1, y: 0.5)
            .matchedGeometryEffect(id: "thumb", in: thumb)
    }

    var body: some View {
        HStack(spacing: 1) {
            ForEach(AppStore.Tab.primary) { tab in
                let active = selection == tab
                Button {
                    withAnimation(.snappy(duration: 0.24)) { selection = tab }
                } label: {
                    Text(tab.rawValue)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(
                            active ? Color.primary : hovered == tab ? Color.primary.opacity(0.8) : Color.secondary
                        )
                        .frame(width: 64, height: 22)
                        .background {
                            if active { activeThumb }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovered = $0 ? tab : (hovered == tab ? nil : hovered) }
                .accessibilityAddTraits(active ? .isSelected : [])
            }

            ambientEndSegment
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                .fill(scheme == .dark ? Color.black.opacity(0.22) : Color.black.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                .strokeBorder(Surface.faintHairline(scheme), lineWidth: 0.5)
        )
        .animation(.easeOut(duration: 0.12), value: hovered)
    }

    /// Rightmost segment inside the single continuous rail: label selects the Ambient Timeline,
    /// embedded micro-switch toggles listening without stealing the tab click.
    private var ambientEndSegment: some View {
        let active = selection == .ambient
        let isFinalizing: Bool = {
            if case .finalizing = ambientSnapshot.phase { return true }
            return false
        }()
        let showsStatusDot = ambientSnapshot.isCapturing || ambientSnapshot.isPrivacyMuted
        return HStack(spacing: 5) {
            Button {
                withAnimation(.snappy(duration: 0.24)) { selection = .ambient }
            } label: {
                HStack(spacing: 4.5) {
                    if isFinalizing {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.58)
                            .frame(width: 7, height: 7)
                    } else if showsStatusDot {
                        Circle()
                            .fill(ambientDotColor)
                            .frame(width: 5.5, height: 5.5)
                    }
                    Text("Ambient")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(
                            active ? Color.primary
                                : hovered == .ambient ? Color.primary.opacity(0.85)
                                : ambientEnabled ? Color.primary.opacity(0.88) : Color.secondary
                        )
                }
                .padding(.leading, 8)
                .frame(height: 22)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Ambient Timeline")
            .accessibilityAddTraits(active ? .isSelected : [])

            Toggle("Always-On Ambient Listening", isOn: $ambientEnabled)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(Palette.accent)
                .labelsHidden()
                .focusable(false)
                .scaleEffect(0.84)
                .padding(.trailing, 4)
        }
        .frame(height: 22)
        .background {
            if active { activeThumb }
        }
        .onHover { hovered = $0 ? .ambient : (hovered == .ambient ? nil : hovered) }
        .help(ambientTooltip)
    }
}

// MARK: - Updates

enum UpdateAction: Equatable {
    case check, install, retry, restart

    var title: String {
        switch self {
        case .check: return "Check Now"
        case .install: return "Install & Restart"
        case .retry: return "Try Again"
        case .restart: return "Restart Now"
        }
    }
}

/// What the Updates row and the banner say, so the two never disagree.
extension AppStore {
    var isDictating: Bool { isRecordingDictation || isTranscribing }

    var updateHeadline: String {
        switch updateStatus {
        case .idle:
            return config.checkForUpdates ? "Checks for new releases every few hours" : "Automatic checks are off"
        case .checking:
            return "Checking…"
        case .upToDate(let checkedAt):
            return "Up to date · checked \(checkedAt.formatted(date: .omitted, time: .shortened))"
        case .available(let release):
            return "Yap \(release.displayVersion) is available"
        case .downloading(let release, let progress):
            return "Downloading \(release.displayVersion)… \(Int((progress * 100).rounded()))%"
        case .installing(let release):
            return "Installing \(release.displayVersion)…"
        case .waitingForIdle(let release):
            return isDictating ? "Waiting to finish dictating…" : (isRecordingMeeting ? "Finish your recording to restart" : "Yap \(release.displayVersion) is ready to install")
        case .failed(let message, _):
            return message
        }
    }

    var updatePrimaryAction: UpdateAction? {
        switch updateStatus {
        case .available: return .install
        case .failed(_, .some): return .retry
        case .waitingForIdle: return .restart
        case .downloading, .installing: return nil
        case .idle, .checking, .upToDate, .failed(_, nil): return .check
        }
    }

    func perform(_ action: UpdateAction) {
        switch action {
        case .check: onCheckForUpdates?()
        case .install, .retry, .restart: onInstallUpdate?()
        }
    }
}

/// A slim card under the top bar while a new release is on offer or on its way in.
private struct UpdateBanner: View {
    @ObservedObject var store: AppStore
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        let status = store.updateStatus
        HStack(spacing: 10) {
            leadingMark(status)
            Text(headline(status))
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(isFailure(status) ? AnyShapeStyle(Color.red) : AnyShapeStyle(.primary))
                .lineLimit(1)
                .truncationMode(.tail)
                .help(store.updateHeadline)
            Spacer(minLength: 8)
            if status.availableRelease != nil, !isFailure(status) {
                Button("Release Notes") { store.onOpenReleaseNotes?() }
                    .buttonStyle(QuietButtonStyle())
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            if let action = store.updatePrimaryAction, action != .check {
                Button(action.title) { store.perform(action) }
                    .buttonStyle(MatteButtonStyle(prominent: true))
                    .disabled(action == .restart && store.isDictating)
            }
            Button {
                store.dismissUpdateBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(QuietButtonStyle())
            .help("Hide until the next release")
            .accessibilityLabel("Dismiss")
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .frame(height: 40)
        .background(shape.fill(Surface.card(scheme).opacity(scheme == .dark ? 0.85 : 0.9)))
        .overlay(alignment: .bottom) {
            if case .downloading(_, let progress) = status {
                GeometryReader { geo in
                    Capsule()
                        .fill(Palette.accent)
                        .frame(width: max(4, geo.size.width * progress), height: 2)
                        .animation(.easeOut(duration: 0.25), value: progress)
                }
                .frame(height: 2)
                .padding(.horizontal, 1)
                .accessibilityHidden(true)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Surface.hairline(scheme), lineWidth: 0.5))
        .shadow(color: .black.opacity(scheme == .dark ? 0.25 : 0.06), radius: 2, y: 1)
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Update")
    }

    @ViewBuilder
    private func leadingMark(_ status: UpdateStatus) -> some View {
        switch status {
        case .installing:
            ProgressView().controlSize(.mini).frame(width: 14)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(.red)
                .frame(width: 14)
        default:
            // The caret from the icon, standing in for "something new to read".
            Capsule().fill(Palette.accent).frame(width: 2.5, height: 15).frame(width: 14)
        }
    }

    private func headline(_ status: UpdateStatus) -> String {
        if case .failed(let message, _) = status { return "Couldn’t update. \(message)" }
        return store.updateHeadline
    }

    private func isFailure(_ status: UpdateStatus) -> Bool {
        if case .failed = status { return true }
        return false
    }
}

// MARK: - Hero

/// The big headline and the line under it, shared by the walkthrough and Home.
private struct Hero<Actions: View>: View {
    let title: String
    let subtitle: String
    var caretColor: Color = Palette.accent
    @ViewBuilder var actions: Actions
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 11) {
            CaretText(text: title, metrics: .display, style: Surface.display(scheme), caretColor: caretColor)
                .font(.system(size: 30, weight: .bold))
                .tracking(-0.75)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            Text(subtitle)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .frame(maxWidth: 292)
                .fixedSize(horizontal: false, vertical: true)

            actions
        }
        .padding(.horizontal, 26)
        .id(title)
        .transition(.opacity.combined(with: .offset(y: 5)))
    }
}

// MARK: - Walkthrough

private struct OnboardingView: View {
    @ObservedObject var store: AppStore
    @ObservedObject private var storage = ModelStorageManager.shared
    @Environment(\.colorScheme) private var scheme
    private let stepCount = 6
    /// Local AI Pack & Storage step: pick Tier 1, 2, or 3 based on real disk space & RAM.
    private let modelsStep = 2
    /// The Nearby explainer, before shortcuts and the final "try it" step.
    private let nearbyStep = 3
    /// Default shortcuts overview where users can inspect or rebind before starting.
    private let shortcutsStep = 4

    private var step: Int { min(max(store.onboardingStep, 0), stepCount - 1) }

    private var modelRecommendation: ModelTierRecommendation {
        storage.hasLoadedSnapshot
            ? storage.snapshot.recommendation
            : ModelTierRecommender.recommendCurrent()
    }

    private var headline: String {
        switch step {
        case 0: return "Your Mac just\nlearned to listen"
        case 1: return store.needsPermission ? "Two quick\npermissions" : "You’re\nall set"
        case modelsStep: return "Local AI Pack\n& Storage"
        case nearbyStep: return "Other Yappers,\nright here"
        case shortcutsStep: return "Your shortcuts,\nready to go"
        default: return "Hold \(store.hotkeyDisplay).\nJust talk."
        }
    }

    private var subtitle: String {
        switch step {
        case 0:
            return "Hold a key, speak, and your words land right where you’re typing. "
                + "Transcribed on this Mac in about 50 ms."
        case 1:
            return store.needsPermission
                ? "Accessibility lets Yap notice your key and paste for you. "
                    + "The microphone is only on while you hold the key."
                : "Yap can hear your key and your voice. Nothing you say leaves this Mac."
        case modelsStep:
            return "Pick the local AI pack that fits your Mac. Downloads run quietly in the "
                + "background — you can start dictating right away and switch tiers anytime."
        case nearbyStep:
            return "Yap can find other Yappers on this network, to share who’s who "
                + "and record one meeting with every Mac’s mic. Your dictation never leaves this Mac."
        case shortcutsStep:
            return "Dictate, read selected text aloud, record meetings, and bookmark moments "
                + "without leaving your app. Keep the defaults or click any shortcut to change it."
        default:
            return "Try it now. Let go and your words land at the cursor. "
                + "Double-tap the key, or tap Space while holding it, to keep talking hands-free."
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            ZStack {
                Hero(title: headline, subtitle: subtitle) {
                    if step == modelsStep {
                        let rec = modelRecommendation
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 5) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(Palette.accent)
                                Text(rec.headerChipText)
                                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Surface.control(scheme))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(Surface.hairline(scheme), lineWidth: 0.5)
                            )

                            Text(rec.reason)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.top, 8)
                    }
                }
                    .padding(.bottom, 26)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .overlay(alignment: .bottom) { bottomBar }

            Stage {
                switch step {
                case 1: PermissionsStage(store: store).transition(.opacity)
                case modelsStep: OnboardingModelsStage(store: store).transition(.opacity)
                case nearbyStep: NearbyIntroStage(store: store).transition(.opacity)
                case shortcutsStep: ShortcutsStage(store: store).transition(.opacity)
                default: DictationStage(store: store, scripted: step == 0).transition(.opacity)
                }
            }
            .frame(width: 288)
            .padding(8)
        }
        .animation(.snappy(duration: 0.3), value: step)
    }

    private var bottomBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                ForEach(0..<stepCount, id: \.self) { index in
                    Button {
                        store.onboardingStep = index
                    } label: {
                        Capsule()
                            .fill(Color.primary.opacity(index == step ? 0.9 : 0.24))
                            .frame(width: index == step ? 16 : 5, height: 5)
                            .frame(height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Step \(index + 1) of \(stepCount)")
                    .accessibilityAddTraits(index == step ? .isSelected : [])
                }
            }

            Spacer()

            if step > 0 {
                Button("Back") { store.onboardingStep = step - 1 }
                    .buttonStyle(MatteButtonStyle())
                    .transition(.opacity)
            }

            Button(step < stepCount - 1 ? "Next" : "Start Using Yap") {
                if step == modelsStep {
                    let chosen = store.onboardingSelectedTier
                        ?? store.config.selectedModelTier
                        ?? modelRecommendation.tier
                    if storage.activeDownloadTier != chosen {
                        storage.installTier(chosen, store: store)
                    } else {
                        store.updateConfig { $0.selectedModelTier = chosen }
                    }
                }
                if step < stepCount - 1 {
                    store.onboardingStep = step + 1
                } else {
                    store.completeOnboarding()
                }
            }
            .buttonStyle(MatteButtonStyle(prominent: step == stepCount - 1))
            .keyboardShortcut(.defaultAction)
        }
        .padding(.leading, 20)
        .padding(.trailing, 12)
        .padding(.bottom, 16)
    }
}

private struct ShortcutsStage: View {
    @ObservedObject var store: AppStore
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            shortcutRow(
                title: "Dictate",
                detail: "Hold to talk"
            ) {
                HotkeyKeysField(
                    keys: [store.hotkeyDisplay],
                    rawSpecs: [store.config.hotkeys.first ?? "fn"],
                    canAdd: false,
                    allowEmpty: false,
                    onSuspend: { store.onSuspendHotkey?($0) },
                    onRecorded: { spec, _ in store.setHotkey(spec, at: 0) },
                    onRemove: { _ in }
                )
            }

            shortcutRow(
                title: "Read aloud",
                detail: "Selection or clipboard"
            ) {
                HotkeyKeysField(
                    keys: store.readClipboardHotkeyDisplay.map { [$0] } ?? [],
                    rawSpecs: store.config.readClipboardHotkey.map { [$0] } ?? [],
                    canAdd: store.readClipboardHotkeyDisplay == nil,
                    allowEmpty: true,
                    emptyAddLabel: "Set…",
                    onSuspend: { store.onSuspendHotkey?($0) },
                    onRecorded: { spec, _ in store.setReadClipboardHotkey(spec) },
                    onRemove: { _ in store.clearReadClipboardHotkey() }
                )
            }

            shortcutRow(
                title: "Meeting",
                detail: "Start or stop"
            ) {
                HotkeyKeysField(
                    keys: store.meetingHotkeyDisplay.map { [$0] } ?? [],
                    rawSpecs: store.config.meetingHotkey.map { [$0] } ?? [],
                    canAdd: store.meetingHotkeyDisplay == nil,
                    allowEmpty: true,
                    emptyAddLabel: "Set…",
                    onSuspend: { store.onSuspendHotkey?($0) },
                    onRecorded: { spec, _ in store.setMeetingHotkey(spec) },
                    onRemove: { _ in store.clearMeetingHotkey() }
                )
            }

            shortcutRow(
                title: "Bookmark",
                detail: "Pin a moment"
            ) {
                HotkeyKeysField(
                    keys: store.meetingBookmarkHotkeyDisplay.map { [$0] } ?? [],
                    rawSpecs: store.config.meetingBookmarkHotkey.map { [$0] } ?? [],
                    canAdd: store.meetingBookmarkHotkeyDisplay == nil,
                    allowEmpty: true,
                    emptyAddLabel: "Set…",
                    onSuspend: { store.onSuspendHotkey?($0) },
                    onRecorded: { spec, _ in store.setMeetingMomentHotkey(spec, note: false) },
                    onRemove: { _ in store.clearMeetingMomentHotkey(note: false) }
                )
            }

            shortcutRow(
                title: "Bookmark + note",
                detail: "Pin with a note"
            ) {
                HotkeyKeysField(
                    keys: store.meetingNoteHotkeyDisplay.map { [$0] } ?? [],
                    rawSpecs: store.config.meetingNoteHotkey.map { [$0] } ?? [],
                    canAdd: store.meetingNoteHotkeyDisplay == nil,
                    allowEmpty: true,
                    emptyAddLabel: "Set…",
                    onSuspend: { store.onSuspendHotkey?($0) },
                    onRecorded: { spec, _ in store.setMeetingMomentHotkey(spec, note: true) },
                    onRemove: { _ in store.clearMeetingMomentHotkey(note: true) }
                )
            }

            Spacer(minLength: 0)

            Text("Click any shortcut to change it, or customize anytime in Settings ▸ Hotkey.")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
        }
        .padding(14)
    }

    private func shortcutRow<Control: View>(
        title: String,
        detail: String,
        @ViewBuilder control: () -> Control
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                Text(detail)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            control()
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(shape.fill(Surface.card(scheme)))
        .overlay(shape.strokeBorder(Surface.hairline(scheme), lineWidth: 0.5))
    }
}

// MARK: - Home

private struct HomeView: View {
    @ObservedObject var store: AppStore
    var chrome: WindowChrome = WindowChrome()
    @Environment(\.colorScheme) private var scheme

    private enum Status {
        case listening, transcribing, off, modelFailed, needsAccessibility, needsMicrophone, fnKeyTaken, loading, ready
    }

    private var status: Status {
        if store.isRecordingDictation { return .listening }
        if store.isTranscribing { return .transcribing }
        if store.config.paused { return .off }
        if !store.state.accessibility { return .needsAccessibility }
        if store.state.microphone != "granted" { return .needsMicrophone }
        if store.fnKeyConflict { return .fnKeyTaken }
        if !store.state.modelReady { return store.state.error == nil ? .loading : .modelFailed }
        return .ready
    }

    private var title: String {
        switch status {
        case .listening: return "Listening"
        case .transcribing: return "Writing\nit down"
        case .off: return "Yap is\nswitched off"
        case .modelFailed: return "The model\ndidn’t load"
        case .needsAccessibility, .needsMicrophone, .fnKeyTaken: return "One step\nto go"
        case .loading: return "Warming up"
        case .ready: return "\(store.config.mode == .hold ? "Hold" : "Press") \(store.hotkeyDisplay).\nJust talk."
        }
    }

    private var subtitle: String {
        let key = store.hotkeyDisplay
        switch status {
        case .listening:
            return store.config.mode == .hold
                ? "Let go of \(key) and your words land at the cursor."
                : "Press \(key) again and your words land at the cursor."
        case .transcribing:
            return "Your words are on their way to the cursor."
        case .off:
            return "\(key) works as usual until you switch Yap back on."
        case .modelFailed:
            return store.state.error ?? "Yap couldn’t load its speech model."
        case .needsAccessibility:
            return "Allow Accessibility so Yap can notice \(key) and paste into your apps."
        case .needsMicrophone:
            return "Allow the microphone so Yap can hear you while \(key) is held."
        case .fnKeyTaken:
            return "macOS is also using the fn key. In Keyboard settings, set “Press 🌐 key to” to Do Nothing."
        case .loading:
            let phase = store.state.phase
            return phase.prefix(1).uppercased() + phase.dropFirst() + ". This takes a few seconds."
        case .ready:
            if store.config.mode == .hold {
                return "Your words land right at the cursor. Double-tap \(store.hotkeyDisplay) to go hands-free."
            }
            return "Your words land right at the cursor, in whatever app you’re using."
        }
    }

    private var showsNotetaker: Bool {
        if store.isRecordingMeeting || store.isFinalizingMeeting || store.selectedMeetingId != nil || store.showingSpeakerProfiles {
            return true
        }
        switch status {
        case .needsAccessibility, .needsMicrophone, .fnKeyTaken, .modelFailed:
            return false
        case .ready, .listening, .transcribing, .loading, .off:
            return !store.historyEntries.isEmpty || !store.meetingSessions.isEmpty
        }
    }

    private var isLiveMeetingFocus: Bool {
        showsNotetaker && !store.showingSpeakerProfiles && store.isRecordingMeeting && store.viewingLiveMeeting
    }

    private var isSavedMeetingFocus: Bool {
        showsNotetaker && !store.showingSpeakerProfiles && !isLiveMeetingFocus && store.selectedMeetingId != nil
    }

    /// True when the user is actively inside a meeting (live recording, finalizing, or reviewing
    /// a saved transcript) so the right pane upgrades into a dedicated meeting companion rail.
    private var isInMeetingFocusWorkspace: Bool {
        isLiveMeetingFocus || isSavedMeetingFocus
    }

    private var showsLibraryDashboard: Bool {
        showsNotetaker && !isInMeetingFocusWorkspace && !store.showingSpeakerProfiles && !store.needsPermission
    }

    /// Keep the library dashboard mounted (hidden, with `isActive = false` -> 0% idle CPU) while
    /// reviewing a meeting or speaker profiles so "Back to Meetings" is instant and preserves scroll.
    private var keepsLibraryDashboardAlive: Bool {
        showsNotetaker && !store.needsPermission
    }

    var body: some View {
        ZStack {
            if keepsLibraryDashboardAlive {
                IsolatedHomeLibraryContainer(
                    store: store,
                    visible: showsLibraryDashboard,
                    colorScheme: scheme
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(showsLibraryDashboard)
            }

            if !showsLibraryDashboard {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        if showsNotetaker {
                            HomeNotetakerView(
                                store: store,
                                sideBySideNotesActive: isInMeetingFocusWorkspace,
                                windowChrome: isInMeetingFocusWorkspace ? chrome : nil,
                                embeddedInRightRail: false
                            )
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            VStack(spacing: 12) {
                                Hero(title: title, subtitle: subtitle, caretColor: status == .off ? .secondary : Palette.accent) {
                                    action.padding(.top, 5)
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                if !store.needsPermission {
                                    HomePilotCard(engine: store.osmoEngine, onOpenSettings: {
                                        store.selectedSettingsCategory = .osmodive
                                        store.selectedTab = .settings
                                    }, compact: false)
                                    .frame(maxWidth: 440)
                                    .padding(.horizontal, 24)
                                    .padding(.bottom, 16)
                                    .animation(nil, value: title)
                                }
                            }
                        }
                    }
                    .animation(.snappy(duration: 0.24), value: showsNotetaker)
                    .animation(.snappy(duration: 0.28), value: title)

                    if isLiveMeetingFocus {
                        MeetingLiveTranscriptRail(store: store)
                            .frame(width: 288)
                            .padding(.trailing, 10)
                            .padding(.top, 10)
                            .padding(.bottom, 10)
                            .transition(.opacity)
                    } else if isSavedMeetingFocus {
                        if store.showsSavedMeetingCompanionRail {
                            MeetingCompanionRail(
                                store: store,
                                headerHeight: chrome.barHeight,
                                translucentOverCover: true
                            ) {
                                withAnimation(.snappy(duration: 0.22)) {
                                    store.meetingNotesPaneOverride = false
                                }
                            }
                            .frame(width: 288)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                    } else if !store.showingSpeakerProfiles {
                        Stage {
                            if store.needsPermission {
                                PermissionsStage(store: store, leads: false).transition(.opacity)
                            } else if store.historyEntries.isEmpty {
                                DictationStage(store: store, scripted: false).transition(.opacity)
                            } else {
                                RecentStage(store: store).transition(.opacity)
                            }
                        }
                        .frame(width: 288)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 8)
                        .animation(.snappy(duration: 0.3), value: store.needsPermission)
                        .animation(.snappy(duration: 0.3), value: store.historyEntries.isEmpty)
                    }
                }
                .background(alignment: .top) {
                    if isSavedMeetingFocus,
                       let doc = store.selectedMeetingDocument,
                       store.config.meetingAlbumArtEnabled
                    {
                        MeetingDetailBackdropOverlay(
                            store: store,
                            coverBackdrops: store.coverBackdrops,
                            doc: doc
                        )
                    }
                }
                .animation(.snappy(duration: 0.22), value: store.showsSavedMeetingCompanionRail)
            }
        }
        .onAppear {
            store.refreshCachedHomeCover()
        }
        .onChange(of: store.historyRevision) { _, _ in
            store.refreshCachedHomeCover()
        }
    }

    @ViewBuilder private var action: some View {
        switch status {
        case .off:
            Button("Switch On") { store.onTogglePaused?(false) }
                .buttonStyle(MatteButtonStyle())
        case .needsAccessibility:
            Button("Allow Accessibility…") {
                store.onRequestAccessibility?()
                store.onOpenSystemSettings?("Privacy_Accessibility")
            }
            .buttonStyle(MatteButtonStyle(prominent: true))
        case .needsMicrophone:
            Button(store.state.microphone == "not requested" ? "Allow Microphone" : "Open Microphone Settings…") {
                if store.state.microphone == "not requested" {
                    store.onRequestMicrophone?()
                } else {
                    store.onOpenSystemSettings?("Privacy_Microphone")
                }
            }
            .buttonStyle(MatteButtonStyle(prominent: true))
        case .fnKeyTaken:
            Button("Open Keyboard Settings…") { store.onOpenKeyboardSettings?() }
                .buttonStyle(MatteButtonStyle(prominent: true))
        case .modelFailed:
            Button("Try Again") {
                if let model = ModelID(rawValue: store.config.model) { store.onSelectModel?(model) }
            }
            .buttonStyle(MatteButtonStyle())
        case .listening, .transcribing, .loading, .ready:
            EmptyView()
        }
    }
}

private struct HomeLibraryDashboardView: View {
    @ObservedObject var store: AppStore
    @Environment(\.colorScheme) private var scheme

    private func defaultUpgradeBanner(_ notice: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return HStack(spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Palette.accent)
            Text(notice)
                .font(.system(size: 11.5))
                .foregroundStyle(.primary.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            Button("Settings") {
                store.dismissDefaultUpgradeNotice()
                store.selectedTab = .settings
                store.selectedSettingsCategory = .dictation
            }
            .buttonStyle(QuietButtonStyle())
            Button("Got it") {
                withAnimation(.easeOut(duration: 0.16)) {
                    store.dismissDefaultUpgradeNotice()
                }
            }
            .buttonStyle(ChipButtonStyle(selected: false))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(shape.fill(Surface.card(scheme)))
        .overlay(shape.strokeBorder(Palette.accent.opacity(0.28), lineWidth: 0.6))
    }

    var body: some View {
        VStack(spacing: 0) {
            if let notice = store.defaultUpgradeNotice {
                defaultUpgradeBanner(notice)
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .transition(.opacity)
            }

            if store.showsHomeStats {
                HomeStatsHeader(store: store, style: store.homeStatsStyle) { meetingId in
                    store.showingSpeakerProfiles = false
                    store.viewingLiveMeeting = false
                    store.selectMeeting(id: meetingId)
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 12)
                .contentShape(Rectangle())
                .contextMenu {
                    ForEach(HomeStatsStyle.allCases) { style in
                        Button {
                            store.setHomeStatsStyle(style)
                        } label: {
                            if store.homeStatsStyle == style {
                                Label(style.title, systemImage: "checkmark")
                            } else {
                                Text(style.title)
                            }
                        }
                    }
                    Divider()
                    Button("Hide header") {
                        store.setShowsHomeStats(false)
                    }
                }
                .transition(.opacity)
            }

            // Home Option B: Dedicated Meetings column (with any ambient follow-up cues at its top) on the left +
            // compact Record card, single-row Ambient status bar, and Recent dictations in the right rail
            // (responsive single-column fallback below 640 pt).
            GeometryReader { geo in
                let useSplitRail = geo.size.width >= 640
                let railWidth: CGFloat = geo.size.width >= 760 ? 288 : max(248, min(288, geo.size.width * 0.37))
                HStack(alignment: .top, spacing: 0) {
                    VStack(spacing: 0) {
                        HomeOpenLoopsStrip(store: store) { sessionId, timestamp in
                            // Ambient loops open their conversation on the Ambient tab, never in MEETINGS.
                            store.openOpenLoopSession(id: sessionId, at: timestamp)
                        }
                        HomeNotetakerView(
                            store: store,
                            sideBySideNotesActive: false,
                            windowChrome: nil,
                            embeddedInRightRail: useSplitRail,
                            libraryOnly: true
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(maxWidth: .infinity, maxHeight: geo.size.height, alignment: .top)
                    .clipped()

                    if useSplitRail {
                        VStack(spacing: 8) {
                            HomeRecordComposerCard(store: store, railWidth: railWidth)
                            HomeCompactAmbientBar(store: store)
                            HomePilotCard(engine: store.osmoEngine) {
                                store.selectedSettingsCategory = .osmodive
                                store.selectedTab = .settings
                            }
                            if store.historyEntries.isEmpty {
                                Stage {
                                    DictationStage(store: store, scripted: false).transition(.opacity)
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            } else {
                                RecentDictationsCard(store: store)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .transition(.opacity)
                            }
                        }
                        .padding(.trailing, 12)
                        .padding(.top, 10)
                        .padding(.bottom, 12)
                        .frame(width: railWidth + 12, height: geo.size.height, alignment: .top)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .animation(.snappy(duration: 0.24), value: store.homeStatsStyle)
        .animation(.snappy(duration: 0.2), value: store.showsHomeStats)
    }
}

private struct HomeLibraryRootView: View {
    let store: AppStore
    let visibility: TabVisibilityModel
    @ObservedObject var appearance: IsolatedTabAppearance

    var body: some View {
        HomeLibraryDashboardView(store: store)
            .environment(\.yapTabVisibility, visibility)
            .environment(\.colorScheme, appearance.colorScheme)
            .tint(Palette.accent)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private final class IsolatedHomeLibraryNSView: NSView {
    private var host: IsolatedTabHostingView<HomeLibraryRootView>?
    private var visibility: TabVisibilityModel?
    private var tabAppearance: IsolatedTabAppearance?
    private weak var observedParent: TabVisibilityModel?
    private var cancellables: Set<AnyCancellable> = []
    private var isLibraryVisible = false
    private var parentActive = true
    private var parentOnScreen = true

    override func layout() {
        super.layout()
        guard let host, !host.isHidden else { return }
        if host.frame != bounds {
            host.frame = bounds
            host.layoutSubtreeIfNeeded()
        }
    }

    private func updateEffectiveVisibility() {
        guard let host, let visibility else { return }
        let effectiveActive = isLibraryVisible && parentActive
        if visibility.isActive != effectiveActive {
            visibility.isActive = effectiveActive
            if !effectiveActive {
                host.allowHiddenLayoutPass = true
            }
        }
        if visibility.isWindowOnScreen != parentOnScreen {
            visibility.isWindowOnScreen = parentOnScreen
            if !effectiveActive {
                host.allowHiddenLayoutPass = true
            }
        }
    }

    func sync(
        store: AppStore,
        visible: Bool,
        colorScheme: ColorScheme,
        parentVisibility: TabVisibilityModel?,
        fallbackActive: Bool,
        fallbackOnScreen: Bool
    ) {
        isLibraryVisible = visible
        if observedParent !== parentVisibility {
            observedParent = parentVisibility
            cancellables.removeAll()
            if let parentVisibility {
                parentActive = parentVisibility.isActive
                parentOnScreen = parentVisibility.isWindowOnScreen
                parentVisibility.$isActive
                    .dropFirst()
                    .sink { [weak self] active in
                        self?.parentActive = active
                        self?.updateEffectiveVisibility()
                    }
                    .store(in: &cancellables)
                parentVisibility.$isWindowOnScreen
                    .dropFirst()
                    .sink { [weak self] onScreen in
                        self?.parentOnScreen = onScreen
                        self?.updateEffectiveVisibility()
                    }
                    .store(in: &cancellables)
            } else {
                parentActive = fallbackActive
                parentOnScreen = fallbackOnScreen
            }
        } else if parentVisibility == nil {
            parentActive = fallbackActive
            parentOnScreen = fallbackOnScreen
        }

        if host == nil && visible {
            let vis = TabVisibilityModel(isActive: parentActive, isWindowOnScreen: parentOnScreen)
            let app = IsolatedTabAppearance(colorScheme: colorScheme)
            let root = HomeLibraryRootView(store: store, visibility: vis, appearance: app)
            let created = IsolatedTabHostingView(rootView: root)
            created.sizingOptions = []
            created.safeAreaRegions = []
            created.translatesAutoresizingMaskIntoConstraints = true
            created.autoresizingMask = []
            created.frame = bounds
            addSubview(created)
            host = created
            visibility = vis
            tabAppearance = app
        }

        guard let host, let tabAppearance else { return }
        let wasHidden = host.isHidden
        if tabAppearance.colorScheme != colorScheme {
            tabAppearance.colorScheme = colorScheme
        }
        updateEffectiveVisibility()
        if host.isHidden != !visible {
            host.isHidden = !visible
        }
        if visible {
            if wasHidden {
                host.resumeFromHiddenIfNeeded()
            }
            if host.frame != bounds {
                host.frame = bounds
            }
        }
    }
}

private struct IsolatedHomeLibraryContainer: NSViewRepresentable {
    let store: AppStore
    let visible: Bool
    let colorScheme: ColorScheme
    @Environment(\.yapTabVisibility) private var parentVisibility
    @Environment(\.yapIsActiveTab) private var fallbackActive
    @Environment(\.yapWindowOnScreen) private var fallbackOnScreen

    func makeNSView(context: Context) -> IsolatedHomeLibraryNSView {
        let view = IsolatedHomeLibraryNSView(frame: .zero)
        view.sync(
            store: store,
            visible: visible,
            colorScheme: colorScheme,
            parentVisibility: parentVisibility,
            fallbackActive: fallbackActive,
            fallbackOnScreen: fallbackOnScreen
        )
        return view
    }

    func updateNSView(_ nsView: IsolatedHomeLibraryNSView, context: Context) {
        nsView.sync(
            store: store,
            visible: visible,
            colorScheme: colorScheme,
            parentVisibility: parentVisibility,
            fallbackActive: fallbackActive,
            fallbackOnScreen: fallbackOnScreen
        )
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: IsolatedHomeLibraryNSView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

private struct MeetingDetailBackdropOverlay: View {
    let store: AppStore
    @ObservedObject var coverBackdrops: AppStore.CoverBackdropModel
    let doc: MeetingTranscriptDocument

    var body: some View {
        let liveBackdrop = coverBackdrops.meetingDetailCoverId == doc.id ? coverBackdrops.meetingDetailCoverBackdrop : nil
        let diskCoverURL = LocalImageGenerator.meetingCoverURL(
            meetingDirectory: MeetingStore.sessionDirectory(id: doc.id)
        )
        let resolvedCover = MeetingCoverStateResolver.memory(
            forMeetingId: doc.id,
            active: MeetingCoverActiveState(
                meetingId: liveBackdrop != nil ? doc.id : nil,
                image: nil,
                path: liveBackdrop?.imagePath,
                palette: liveBackdrop?.palette,
                caption: ""
            ),
            albumArtEnabled: store.config.meetingAlbumArtEnabled,
            previewCoverURL: store.previewMeetingCoverURL,
            diskCoverURL: diskCoverURL
        )
        let isGenerating = coverBackdrops.meetingDetailGeneratingCoverId == doc.id
        let showLivingFallback = isGenerating && resolvedCover.path == nil && resolvedCover.palette == nil
        if resolvedCover.path != nil || resolvedCover.palette != nil || showLivingFallback {
            let fallbackTriad = CoverFallbackGradient.triad(forMeetingTitle: doc.title, id: doc.id)
            AppleMusicCoverBackdrop(
                image: resolvedCover.image,
                imagePath: resolvedCover.path,
                palette: resolvedCover.palette,
                fallbackColors: showLivingFallback ? (fallbackTriad.0, fallbackTriad.2) : nil,
                height: 300,
                opacity: 0.62,
                revision: liveBackdrop?.revision ?? 0
            )
            .allowsHitTesting(false)
        }
    }
}

// MARK: - The stage

/// The recessed pane on the right, where little windows show what Yap is doing.
private struct Stage<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        ZStack { content }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                shape.fill(
                    Surface.stage(scheme)
                        .shadow(.inner(color: .black.opacity(scheme == .dark ? 0.28 : 0.07), radius: 3, y: 1)))
            )
            .clipShape(shape)
            .overlay(shape.strokeBorder(Surface.faintHairline(scheme), lineWidth: 0.5))
    }
}

/// A small window drawn on the stage.
private struct MiniWindow<Header: View, Content: View>: View {
    var lifted = true
    @ViewBuilder var header: Header
    @ViewBuilder var content: Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 10)
                .frame(height: 27)
            Rectangle().fill(Surface.faintHairline(scheme)).frame(height: 0.5)
            content
        }
        .background(shape.fill(Surface.card(scheme)))
        .clipShape(shape)
        .overlay(shape.strokeBorder(Surface.hairline(scheme), lineWidth: 0.5))
        .shadow(
            color: .black.opacity(scheme == .dark ? (lifted ? 0.42 : 0.24) : (lifted ? 0.13 : 0.07)),
            radius: lifted ? 16 : 8, y: lifted ? 8 : 3)
    }
}

/// Three grey dots and a centred title.
private struct MiniTitleBar: View {
    let title: String

    var body: some View {
        ZStack {
            HStack(spacing: 4.5) {
                ForEach(0..<3, id: \.self) { _ in
                    Circle().fill(Color.primary.opacity(0.17)).frame(width: 6.5, height: 6.5)
                }
                Spacer()
            }
            Text(title)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
        }
    }
}

enum DictationDemoPhase: Equatable {
    case waiting, listening, transcribing, landed
}

/// A message being written by voice: the pill listens, then the words land at the caret.
/// In the walkthrough it plays a canned take on a loop; otherwise it shows your own.
private struct DictationStage: View {
    @ObservedObject var store: AppStore
    let scripted: Bool
    @StateObject private var pill = HUDModel()
    @State private var scriptPhase = DictationDemoPhase.waiting
    @State private var since = Date()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    private static let sample = "Thursday works. Let’s meet at 10:30, the usual place."

    private var liveText: String? {
        guard let last = store.lastDictation, last.at >= since else { return nil }
        return last.text
    }

    private var phase: DictationDemoPhase {
        if let pinned = store.pinnedDemoPhase { return pinned }
        if scripted { return reduceMotion ? .landed : scriptPhase }
        if store.isRecordingDictation { return .listening }
        if store.isTranscribing { return .transcribing }
        return liveText == nil ? .waiting : .landed
    }

    private var text: String? {
        guard phase == .landed else { return nil }
        return scripted ? Self.sample : liveText ?? Self.sample
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            MiniWindow(lifted: false) {
                MiniTitleBar(title: "Notes")
            } content: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Trip prep")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.primary.opacity(0.8))
                    ForEach(["1. Renew the passport", "2. Book the airport cab", "3. Water the plants"], id: \.self) {
                        Text($0).font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .frame(width: 240)
            .offset(x: 66)
            .opacity(0.9)

            MiniWindow {
                MiniTitleBar(title: "Messages")
            } content: {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        Text("To:").foregroundStyle(.tertiary)
                        Text("Sam")
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Surface.wash(scheme), in: Capsule())
                    }
                    .font(.system(size: 11))
                    .padding(.horizontal, 12)
                    .frame(height: 28)

                    Rectangle().fill(Surface.faintHairline(scheme)).frame(height: 0.5)

                    field
                        .font(.system(size: 12))
                        .lineSpacing(3)
                        .frame(maxWidth: .infinity, minHeight: 38, alignment: .topLeading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                }
            }
            .frame(width: 252)
            .offset(x: 16, y: 88)
        }
        .frame(width: 288, height: 204, alignment: .topLeading)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 40)
        .overlay(alignment: .bottom) {
            // The real pill, exactly as it appears at the bottom of the screen.
            HUDView(model: pill)
                .frame(height: 64)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .onChange(of: phase, initial: true) { _, phase in
            switch phase {
            case .listening: pill.content = .listening(handsFree: false)
            case .transcribing: pill.content = .transcribing
            case .waiting, .landed: pill.content = nil
            }
        }
        .onChange(of: scripted, initial: true) { _, scripted in
            since = Date()
            if scripted || store.pinnedDemoPhase != nil {
                pill.levelProvider = Self.sampleLevel
            } else {
                pill.levelProvider = { [weak store] in store?.levelProvider?() ?? 0 }
            }
        }
        .task(id: scripted) {
            guard scripted, !reduceMotion, store.pinnedDemoPhase == nil else { return }
            let script: [(DictationDemoPhase, Double)] = [
                (.waiting, 1.1), (.listening, 2.5), (.transcribing, 0.3), (.landed, 3.8),
            ]
            while !Task.isCancelled {
                for (phase, seconds) in script {
                    scriptPhase = phase
                    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                    if Task.isCancelled { return }
                }
            }
        }
    }

    @ViewBuilder private var field: some View {
        if let text {
            CaretText(text: text, metrics: .body, style: Color.primary.opacity(0.92))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .transition(.opacity.animation(.easeOut(duration: 0.16)))
        } else {
            HStack(spacing: 4) {
                CaretMark()
                if !scripted && phase == .waiting {
                    Text("Hold \(store.hotkeyDisplay) and say something").foregroundStyle(.tertiary)
                }
            }
        }
    }

    /// Syllable-like bursts, so the canned take moves the pill the way a voice does.
    private static let sampleLevel: () -> Float = {
        let time = Date().timeIntervalSinceReferenceDate
        let speech = abs(sin(time * 5.3)) * (0.55 + 0.45 * sin(time * 1.7 + 1))
        return Float(0.08 + 0.6 * speech)
    }
}

/// Home once there is history: the day's numbers behind, the latest dictations in front.
private struct RecentStage: View {
    @ObservedObject var store: AppStore
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geometry in
            // As many rows as the pane has room for, so a taller window shows more.
            let rows = min(6, max(1, Int((geometry.size.height - 150) / 55)))
            ZStack(alignment: .topLeading) {
                MiniWindow(lifted: false) {
                    MiniTitleBar(title: store.stats.title)
                } content: {
                    HStack(alignment: .top, spacing: 0) {
                        stat("\(store.stats.dictations)", store.stats.dictations == 1 ? "dictation" : "dictations")
                        stat("\(store.stats.words)", store.stats.words == 1 ? "word" : "words")
                        if let ms = store.stats.averageMs { stat("\(ms)", "ms each") }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 9)
                    .padding(.bottom, 24)
                }
                .frame(width: 240)
                .offset(x: 66)
                .opacity(0.9)

                MiniWindow {
                    RecentHeader(store: store)
                } content: {
                    VStack(spacing: 0) {
                        ForEach(Array(store.historyDays.lazy.flatMap(\.items).prefix(rows))) { item in
                            RecentRow(item: item) { store.onCopyText?(item.entry.text) }
                        }
                        Rectangle().fill(Surface.faintHairline(scheme)).frame(height: 0.5)
                            .padding(.top, 3)
                        Button {
                            store.selectedTab = .history
                        } label: {
                            HStack(spacing: 3) {
                                Text("All Dictations")
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 8, weight: .semibold))
                                    .offset(y: -0.5)
                            }
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 20)
                        }
                        .buttonStyle(QuietButtonStyle())
                        .padding(3)
                    }
                }
                .frame(width: 256)
                .offset(x: 16, y: 74)
            }
            .padding(.top, 16)
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value)
                .font(.system(size: 17, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.primary.opacity(0.9))
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
        .frame(width: 70, alignment: .leading)
    }
}

/// What Yap is doing right now, with the bars that flow into its caret.
private struct RecentHeader: View {
    @ObservedObject var store: AppStore

    var body: some View {
        HStack(spacing: 7) {
            Text(store.isRecordingDictation ? "Listening" : store.isTranscribing ? "Transcribing" : "Recent")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            Spacer()
            LevelBars(active: store.isRecordingDictation, busy: store.isTranscribing, levelProvider: store.levelProvider)
                .frame(width: 29, height: 11)
        }
        .padding(.horizontal, 2)
    }
}

/// The HUD's bars at a smaller size: your voice, brightening toward the orange caret.
private struct LevelBars: View {
    let active: Bool
    let busy: Bool
    let levelProvider: (() -> Float)?

    var body: some View {
        Group {
            if active || busy {
                TabVisibilityReader { isActiveTab, windowOnScreen in
                    let shouldTick = isActiveTab && windowOnScreen
                    if shouldTick {
                        TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: !shouldTick)) { timeline in
                            Canvas { context, size in
                                draw(in: &context, size: size, time: timeline.date.timeIntervalSinceReferenceDate)
                            }
                        }
                    } else {
                        Canvas { context, size in
                            draw(in: &context, size: size, time: 0)
                        }
                    }
                }
            } else {
                Canvas { context, size in
                    draw(in: &context, size: size, time: 0)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let level: CGFloat = pow(CGFloat(levelProvider?() ?? 0), 0.65)
        let resting: [CGFloat] = [0.3, 0.6, 0.9, 0.5, 0.35]
        let width: CGFloat = 2
        let gap: CGFloat = 2
        var x: CGFloat = 0
        for (index, rest) in resting.enumerated() {
            let position: CGFloat = CGFloat(index) / CGFloat(resting.count - 1)
            let speed: Double = 7.5 + Double(index % 3) * 1.9
            let wobble: CGFloat = 0.62 + 0.38 * CGFloat(sin(time * speed + Double(index) * 1.7))
            let envelope: CGFloat = 0.55 + 0.45 * sin(CGFloat.pi * position)
            var fraction: CGFloat = rest
            var opacity: CGFloat = 0.2 + 0.25 * position
            if active {
                fraction = min(1, max(level, 0.12) * envelope * wobble * 1.5)
                opacity = 0.35 + 0.6 * position
            }
            if busy {
                fraction = 0
                opacity = 0.2 + 0.8 * CGFloat(max(0, sin(time * 8 - Double(index) * 0.8)))
            }
            let height: CGFloat = width + (size.height - width) * fraction
            let rect = CGRect(x: x, y: (size.height - height) / 2, width: width, height: height)
            context.fill(Capsule().path(in: rect), with: .color(.primary.opacity(opacity)))
            x += width + gap
        }
        let caret = CGRect(x: x + 2, y: 0, width: width, height: size.height)
        context.fill(Capsule().path(in: caret), with: .color(Palette.accent))
    }
}

private struct RecentRow: View {
    let item: HistoryItem
    let onCopy: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false
    @State private var copied = false

    var body: some View {
        Button {
            onCopy()
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
        } label: {
            VStack(alignment: .leading, spacing: 2.5) {
                Text(item.entry.text)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.primary.opacity(0.92))
                    .lineLimit(2)
                    .lineSpacing(1.5)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 4) {
                    if copied {
                        Text("Copied").foregroundStyle(Palette.accent)
                    } else if hovering {
                        Text("Click to copy")
                    } else {
                        Text(item.stamp)
                        if let ms = item.entry.transcribeMs { Text("· \(Int(ms)) ms") }
                    }
                }
                .font(.system(size: 9.5))
                .monospacedDigit()
                .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 9)
            .padding(.vertical, 6.5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Surface.wash(scheme))
                    .opacity(hovering ? 1 : 0)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 3)
        .padding(.top, 3)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .accessibilityHint("Copies this dictation")
    }
}

/// What macOS has to allow before Yap can work.
private struct PermissionsStage: View {
    @ObservedObject var store: AppStore
    /// Whether the next step gets the orange button. Home leaves that to its headline.
    var leads = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PermissionCard(
                symbol: "accessibility",
                title: "Accessibility",
                detail: store.state.accessibility ? "Allowed" : "Hotkey and pasting",
                done: store.state.accessibility
            ) {
                Button("Allow…") {
                    store.onRequestAccessibility?()
                    store.onOpenSystemSettings?("Privacy_Accessibility")
                }
                .buttonStyle(MatteButtonStyle(prominent: leads))
            }

            PermissionCard(
                symbol: "mic.fill",
                title: "Microphone",
                detail: store.state.microphone == "granted" ? "Allowed" : "Only while you talk",
                done: store.state.microphone == "granted"
            ) {
                // Accessibility comes first, so only one button asks for attention at a time.
                Button(store.state.microphone == "not requested" ? "Allow" : "Open…") {
                    if store.state.microphone == "not requested" {
                        store.onRequestMicrophone?()
                    } else {
                        store.onOpenSystemSettings?("Privacy_Microphone")
                    }
                }
                .buttonStyle(MatteButtonStyle(prominent: leads && store.state.accessibility))
            }

            if store.usesFnKey {
                PermissionCard(
                    symbol: "globe",
                    title: "The fn key",
                    detail: store.fnKeyFree ? "Free for Yap" : "Set it to Do Nothing",
                    done: store.fnKeyFree
                ) {
                    Button("Open…") { store.onOpenKeyboardSettings?() }
                        .buttonStyle(MatteButtonStyle())
                }
            }

            PilotScreenRecordingPermissionRow(engine: store.osmoEngine)

            Spacer(minLength: 0)

            HStack(spacing: 5) {
                Image(systemName: "lock.fill").font(.system(size: 9))
                Text("Your audio never leaves this Mac.")
            }
            .font(.system(size: 11))
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity)
        }
        .padding(12)
    }
}

private struct PilotScreenRecordingPermissionRow: View {
    @ObservedObject var engine: OsmoEngine

    var body: some View {
        PermissionCard(
            symbol: "rectangle.dashed.badge.record",
            title: "Screen Recording",
            detail: engine.screenRecordingGranted ? "Allowed" : "Optional — reopen after allowing",
            done: engine.screenRecordingGranted
        ) {
            Button(engine.screenRecordingGranted ? "Open…" : "Allow…") {
                engine.requestScreenRecording()
            }
            .buttonStyle(MatteButtonStyle())
        }
    }
}

private struct PermissionCard<Trailing: View>: View {
    let symbol: String
    let title: String
    let detail: String
    let done: Bool
    @ViewBuilder var trailing: Trailing
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(done ? Color.green.opacity(0.16) : Surface.wash(scheme))
                Image(systemName: done ? "checkmark" : symbol)
                    .font(.system(size: done ? 11.5 : 13, weight: done ? .bold : .medium))
                    .foregroundStyle(done ? Color.green : Color.primary.opacity(0.8))
            }
            .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 1.5) {
                Text(title).font(.system(size: 12.5, weight: .medium))
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
            }

            Spacer(minLength: 4)

            if !done { trailing }
        }
        .padding(.leading, 10)
        .padding(.trailing, 9)
        .frame(height: 50)
        .background(shape.fill(Surface.card(scheme)))
        .overlay(shape.strokeBorder(Surface.hairline(scheme), lineWidth: 0.5))
        .shadow(color: .black.opacity(scheme == .dark ? 0.24 : 0.06), radius: 6, y: 2)
        .accessibilityElement(children: .contain)
    }
}

// MARK: - History

private struct HistoryView: View {
    @ObservedObject var store: AppStore
    @Environment(\.colorScheme) private var scheme
    @State private var query = ""
    @State private var moodFilter: MeetingEmotion? = nil
    @State private var onlyNotMe = false
    @State private var confirmClear = false
    @FocusState private var searchFocused: Bool

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var hasActiveFilter: Bool { moodFilter != nil || onlyNotMe }

    private struct Filter: Equatable {
        let query: String
        let mood: MeetingEmotion?
        let notMe: Bool
        let revision: Int
    }
    @State private var filtered: (key: Filter, days: [HistoryDay])?

    nonisolated private static func matchingDays(_ days: [HistoryDay], filter: Filter) -> [HistoryDay] {
        let query = filter.query, mood = filter.mood, notMe = filter.notMe
        return days.compactMap { day in
            guard !Task.isCancelled else { return nil }
            let items = day.items.filter { item in
                let e = item.entry
                if notMe && e.isByMe { return false }
                if let mood, e.parsedEmotion != mood { return false }
                if !query.isEmpty {
                    let textHit = e.text.localizedCaseInsensitiveContains(query)
                        || e.raw?.localizedCaseInsensitiveContains(query) == true
                        || e.speaker?.localizedCaseInsensitiveContains(query) == true
                        || e.parsedEmotion?.label.localizedCaseInsensitiveContains(query) == true
                    if !textHit { return false }
                }
                return true
            }
            return items.isEmpty ? nil : HistoryDay(title: day.title, items: items, dayKey: day.dayKey)
        }
    }

    var body: some View {
        let filter = Filter(query: trimmedQuery, mood: moodFilter, notMe: onlyNotMe, revision: store.historyRevision)
        let searching = !filter.query.isEmpty || hasActiveFilter
        let waiting = searching && filtered?.key != filter
        let days = searching ? (filtered?.days ?? []) : store.historyDays
        let summary = store.historyFilters
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    searchField
                    Button("Clear…") { confirmClear = true }
                        .buttonStyle(MatteButtonStyle())
                        .disabled(store.historyEntries.isEmpty)
                        .help("Delete every saved dictation")
                }

                if !store.historyEntries.isEmpty && (summary.hasAnyMood || summary.notMeCount > 0 || hasActiveFilter) {
                    filterBar(summary: summary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 8)

            if waiting {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if days.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1, pinnedViews: [.sectionHeaders]) {
                        ForEach(days) { day in
                            Section {
                                ForEach(day.items) { item in
                                    HistoryRow(
                                        item: item,
                                        onCopy: { store.onCopyText?($0) },
                                        onDelete: { store.onDeleteHistoryEntry?(item.entry) }
                                    )
                                }
                            } header: {
                                HistoryDaySectionHeader(
                                    day: day,
                                    isFirst: day.id == days.first?.id,
                                    store: store
                                )
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 12)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background {
            // ⌘F, without a visible button.
            TabVisibilityReader { active, _ in
                if active {
                    Button("Search") { searchFocused = true }
                    .keyboardShortcut("f", modifiers: .command)
                    .opacity(0)
                    .accessibilityHidden(true)
                }
            }
            TabActivityObserver { active in
                if !active { searchFocused = false }
            }
        }
        .task(id: filter) {
            guard searching else { filtered = nil; return }
            let source = store.historyDays
            let result = await PageLoading.run { Self.matchingDays(source, filter: filter) }
            if !Task.isCancelled { filtered = (filter, result) }
        }
        .alert("Clear your dictation history?", isPresented: $confirmClear) {
            Button("Cancel", role: .cancel) {}
            Button("Clear History", role: .destructive) { store.clearHistory() }
        } message: {
            Text("Every saved dictation is deleted from this Mac. This can’t be undone.")
        }
    }

    private var searchField: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
            StablePlaceholderTextField(
                placeholder: "Search dictations",
                text: $query,
                font: .system(size: 12.5)
            )
            .focused($searchFocused)
            .onExitCommand {
                query = ""
                searchFocused = false
            }
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            } else if !store.historyEntries.isEmpty {
                Text("\(store.historyEntries.count)")
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 26)
        .background(shape.fill(scheme == .dark ? Color.black.opacity(0.2) : Color.white.opacity(0.7)))
        .overlay(
            shape.strokeBorder(
                searchFocused ? Palette.accent.opacity(0.7) : Surface.hairline(scheme),
                lineWidth: searchFocused ? 1 : 0.5)
        )
        .animation(.easeOut(duration: 0.12), value: searchFocused)
    }

    private func filterBar(summary: HistorySnapshot.FilterSummary) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                historyFilterPill(
                    title: "All",
                    dotColor: nil,
                    active: !hasActiveFilter
                ) {
                    withAnimation(.easeOut(duration: 0.14)) {
                        moodFilter = nil
                        onlyNotMe = false
                    }
                }

                ForEach(VibePalette.moodOrder, id: \.self) { mood in
                    let count = summary.moodCounts[mood] ?? 0
                    if count > 0 || moodFilter == mood {
                        historyFilterPill(
                            title: count > 0 ? "\(mood.label) \(count)" : mood.label,
                            dotColor: VibePalette.mood(mood, scheme),
                            active: moodFilter == mood
                        ) {
                            withAnimation(.easeOut(duration: 0.14)) {
                                moodFilter = moodFilter == mood ? nil : mood
                                if moodFilter != nil { onlyNotMe = false }
                            }
                        }
                    }
                }

                if summary.notMeCount > 0 || onlyNotMe {
                    let notMeCount = summary.notMeCount
                    historyFilterPill(
                        title: notMeCount > 0 ? "Not me \(notMeCount)" : "Not me",
                        dotColor: Palette.accent,
                        active: onlyNotMe
                    ) {
                        withAnimation(.easeOut(duration: 0.14)) {
                            onlyNotMe.toggle()
                            if onlyNotMe { moodFilter = nil }
                        }
                    }
                }
            }
        }
    }

    private func historyFilterPill(
        title: String,
        dotColor: Color?,
        active: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let dotColor {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 5.5, height: 5.5)
                }
                Text(title)
                    .font(.system(size: 10.5, weight: active ? .semibold : .medium).monospacedDigit())
                    .foregroundStyle(active ? (dotColor ?? .primary) : .secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(
                Capsule().fill(
                    active
                        ? (dotColor ?? Palette.accent).opacity(scheme == .dark ? 0.16 : 0.12)
                        : Surface.control(scheme).opacity(0.65)
                )
            )
            .overlay(
                Capsule().strokeBorder(
                    active ? (dotColor ?? Palette.accent).opacity(0.45) : Surface.hairline(scheme),
                    lineWidth: 0.5
                )
            )
        }
        .buttonStyle(.plain)
    }

    private var emptyState: some View {
        let filtering = !store.historyEntries.isEmpty
        return VStack(spacing: 6) {
            HStack(spacing: 4) {
                Text(filtering ? "No matches" : "Nothing here yet")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.85))
                if !filtering { CaretMark(metrics: CaretMetrics(width: 2, height: 17, drop: 0, gap: 0)) }
            }
            Text(
                filtering
                    ? (trimmedQuery.isEmpty
                        ? "No dictations match the active filter."
                        : "Nothing you’ve dictated matches “\(trimmedQuery)”.")
                    : store.config.history
                        ? "Hold \(store.hotkeyDisplay) and speak. What you say is kept here, on this Mac."
                        : "Keeping a history is turned off in Settings."
            )
            .font(.system(size: 12.5))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 300)
            if hasActiveFilter {
                Button("Reset filters") {
                    moodFilter = nil
                    onlyNotMe = false
                }
                .buttonStyle(MatteButtonStyle())
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 30)
    }
}

private struct DaySleeve: Sendable {
    let url: URL
    let asset: CoverAsset
    let manifest: HomeDayCoverManifest?

    static func load(dayKey: String, preview: URL?, manifest: HomeDayCoverManifest? = nil) -> Self? {
        if let preview, let asset = CoverAsset.load(preview) {
            return Self(url: preview, asset: asset, manifest: manifest)
        }
        guard let cached = HomeDayCoverEvolution.cachedCover(forDayKey: dayKey),
              let asset = CoverAsset.load(cached.url) else { return nil }
        return Self(url: cached.url, asset: asset, manifest: cached.manifest)
    }
}

private struct HistoryDaySectionHeader: View {
    let day: HistoryDay
    let isFirst: Bool
    @ObservedObject var store: AppStore

    @Environment(\.colorScheme) private var scheme
    @State private var showCoverPopover = false
    @State private var selectedVersion: Int? = nil

    @State private var sleeve: DaySleeve?
    @State private var versionImage: NSImage?

    var body: some View {
        HStack(spacing: 7) {
            if let cached = sleeve {
                let manifest = cached.manifest
                let activeEntry: HomeDayCoverVersion? = {
                    if let selectedVersion, let found = manifest?.versions.first(where: { $0.version == selectedVersion }) {
                        return found
                    }
                    return manifest?.currentEntry
                }()
                let displayedImage = versionImage ?? cached.asset.image
                let dayWords = day.items.reduce(0) { $0 + $1.wordCount }
                let aesthetic = activeEntry?.aesthetic ?? manifest?.aesthetic ?? store.config.homeCoverAesthetic
                let caption: String = {
                    if let existing = activeEntry?.captionLine, !existing.isEmpty {
                        return existing
                    }
                    return HomeDayCoverEvolution.captionLine(
                        wordsToday: max(dayWords, activeEntry?.wordsThen ?? 0),
                        peakHour: nil,
                        lastHourWords: 0,
                        hour: 15
                    )
                }()
                let versions: [CoverVersionEntry] = (manifest?.versions ?? []).map(\.asCoverVersionEntry)
                let eyebrow: String = {
                    if let activeEntry, (manifest?.versions.count ?? 0) > 1 {
                        return "\(day.title) · version \(activeEntry.version) · \(aesthetic.displayName)"
                    }
                    return "\(day.title) · \(aesthetic.displayName)"
                }()

                Button {
                    showCoverPopover.toggle()
                } label: {
                    FramelessAlbumSleeve(
                        image: cached.asset.image,
                        palette: cached.asset.palette,
                        fallbackColors: (
                            Color(red: 0.11, green: 0.12, blue: 0.16),
                            Color(red: 0.24, green: 0.18, blue: 0.22)
                        ),
                        size: 22,
                        cornerRadius: 5,
                        glowStyle: .crispThumb
                    )
                }
                .buttonStyle(.plain)
                .help("\(day.title) cover · click to inspect or save")
                .popover(isPresented: $showCoverPopover, arrowEdge: .trailing) {
                    CoverArtPopover(
                        image: displayedImage,
                        fallbackColors: (
                            Color(red: 0.11, green: 0.12, blue: 0.16),
                            Color(red: 0.24, green: 0.18, blue: 0.22)
                        ),
                        captionLine: caption,
                        accentColor: Palette.accent,
                        suggestedSaveName: "yap-day-\(day.dayKey ?? "cover")",
                        eyebrowLabel: eyebrow,
                        versions: versions,
                        activeVersion: activeEntry?.version,
                        versionDirectory: manifest != nil ? LocalImageGenerator.homeCoversDirectory : nil,
                        versionCountUnit: "words",
                        showRegenerateButton: false,
                        isLandscape: true,
                        onSelectVersion: { entry in
                            selectedVersion = entry.version
                        }
                    )
                }
            }

            Text(day.title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 10)
        .padding(.top, isFirst ? 2 : 12)
        .padding(.bottom, 4)
        .background(Surface.windowTint(scheme))
        .task(id: "\(day.dayKey ?? "")|\(store.homeCoverRevision)") {
            guard let key = day.dayKey else { sleeve = nil; return }
            let preview = store.previewHistoryDayCovers[key]
            let loaded = await PageLoading.run { DaySleeve.load(dayKey: key, preview: preview) }
            guard !Task.isCancelled else { return }
            selectedVersion = nil
            versionImage = nil
            sleeve = loaded
        }
        .task(id: selectedVersion) {
            guard let selectedVersion,
                  let entry = sleeve?.manifest?.versions.first(where: { $0.version == selectedVersion }) else { return }
            let asset = await PageLoading.run {
                CoverAsset.load(LocalImageGenerator.homeCoversDirectory.appendingPathComponent(entry.fileName))
            }
            if !Task.isCancelled { versionImage = asset?.image }
        }
    }
}

private struct HistoryRow: View {
    let item: HistoryItem
    let onCopy: (String) -> Void
    let onDelete: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false
    @State private var copied = false

    private var detail: String {
        // A dictation synced from a paired device says where it came from, spelled as given.
        var parts = [item.entry.syncId != nil
            ? item.entry.delivery
            : item.entry.delivery.split(separator: "+").map { $0.capitalized }.joined(separator: " and ")]
        if let ms = item.entry.transcribeMs { parts.append("\(Int(ms)) ms") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(item.time)
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(.tertiary)
                .frame(width: 56, alignment: .leading)

            VStack(alignment: .leading, spacing: 3) {
                Text(item.entry.text)
                    .font(.system(size: 13))
                    .lineSpacing(2)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let raw = item.entry.raw, raw != item.entry.text {
                    Text("Heard “\(raw)”")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                HStack(spacing: 8) {
                    Text(detail)
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)

                    if !item.entry.isByMe {
                        let label = item.entry.speaker ?? "Not you"
                        HStack(spacing: 4) {
                            Image(systemName: "person.fill")
                                .font(.system(size: 8.5, weight: .semibold))
                            Text(label)
                                .font(.system(size: 10, weight: .medium))
                        }
                        .foregroundStyle(Palette.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule().fill(Palette.accent.opacity(scheme == .dark ? 0.14 : 0.10))
                        )
                        .overlay(
                            Capsule().strokeBorder(Palette.accent.opacity(0.35), lineWidth: 0.5)
                        )
                        .help("Voice ID detected this dictation wasn’t spoken by you")
                    } else if let mood = item.entry.parsedEmotion {
                        let col = VibePalette.mood(mood, scheme)
                        HStack(spacing: 4) {
                            Circle()
                                .fill(col)
                                .frame(width: 5, height: 5)
                            Text(mood.label)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(col)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule().fill(col.opacity(scheme == .dark ? 0.12 : 0.10))
                        )
                    }
                }
            }

            HStack(spacing: 2) {
                Button {
                    copy(item.entry.text)
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(copied ? Palette.accent : Color.secondary)
                        .frame(width: 22, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Copy")
                .accessibilityLabel("Copy")

                Button {
                    onDelete()
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.secondary)
                        .frame(width: 22, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Delete dictation")
                .accessibilityLabel("Delete dictation")
            }
            .opacity(hovering || copied ? 1 : 0)
            .allowsHitTesting(hovering || copied)
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Surface.wash(scheme))
                .opacity(hovering ? 1 : 0)
        )
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .contextMenu {
            Button("Copy") { copy(item.entry.text) }
            if let raw = item.entry.raw, raw != item.entry.text {
                Button("Copy What Was Heard") { copy(raw) }
            }
            Divider()
            Button("Delete", role: .destructive) { onDelete() }
        }
    }

    private func copy(_ text: String) {
        onCopy(text)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
    }
}

// MARK: - Settings

private struct SettingsView: View {
    @ObservedObject var store: AppStore
    @ObservedObject private var navigation: AppStore.SettingsNavigationModel
    @State private var newWord = ""
    @State private var newPhrase = ""
    @State private var newReplacement = ""
    @State private var newSnippetTrigger = ""
    @State private var newSnippetExpansion = ""
    @State private var newVoiceCommandPhrase = ""
    @State private var newVoiceCommandAction: VoiceCommandRule.Action = .pressReturn
    @State private var newVoiceCommandShortcut = ""
    @State private var showMoreModels = false
    @State private var showIndividualModels = false
    @State private var searchQuery = ""
    @State private var editingLearned: LearnedEntry?
    @State private var confirmForgetAllLearned = false
    @Environment(\.colorScheme) private var scheme

    init(store: AppStore) {
        _store = ObservedObject(wrappedValue: store)
        _navigation = ObservedObject(wrappedValue: store.settingsNavigation)
    }

    private let presets: [(label: String, spec: String)] = [
        ("fn", "fn"),
        ("Right ⌥", "right_option"),
        ("Left ⌥", "left_option"),
        ("Right ⌘", "right_command"),
        ("⌃⌥Space", "ctrl+opt+space"),
        ("F18", "f18"),
    ]

    private struct SearchEntry: Identifiable {
        let id: String
        let sectionID: String
        let title: String
        let keywords: String
        let category: AppStore.SettingsCategory
    }

    private static let searchCatalog: [SearchEntry] = [
        SearchEntry(id: "hotkey-key", sectionID: "hotkey", title: "Dictation key & presets", keywords: "hotkey shortcut fn option command space f18 trigger hold toggle hands-free", category: .shortcuts),
        SearchEntry(id: "hotkey-meeting", sectionID: "hotkey", title: "Meeting toggle shortcut", keywords: "meeting record hotkey shortcut keybind", category: .shortcuts),
        SearchEntry(id: "hotkey-bookmark", sectionID: "hotkey", title: "Meeting bookmark & note shortcuts", keywords: "bookmark meeting note timestamp moment mark pin quick note keybind shortcut", category: .shortcuts),
        SearchEntry(id: "hotkey-read", sectionID: "hotkey", title: "Read clipboard shortcut", keywords: "read clipboard narration tts speak aloud voice keybind shortcut", category: .shortcuts),
        SearchEntry(id: "hotkey-speak-image", sectionID: "hotkey", title: "Speak-an-Image shortcut", keywords: "speak image art flux klein visual picture overlay keybind shortcut", category: .shortcuts),
        SearchEntry(id: "models-storage", sectionID: "storage", title: "Model storage & tiers", keywords: "storage tier disk space free reclaim trim delete core essentials smart expressive full studio pack model manager", category: .models),
        SearchEntry(id: "models-localllm", sectionID: "localllm", title: "Local language model", keywords: "llm mlx gemma qwen lfm language model rewrite polish ram memory download local ai", category: .models),
        SearchEntry(id: "models-imggen", sectionID: "imggen", title: "Local album art & Speak-an-Image (FLUX.2-Klein-4B)", keywords: "image album art cover flux klein 4b mlx 512 visual speak-an-image color tinting download apache", category: .models),
        SearchEntry(id: "models-tts", sectionID: "tts", title: "Read Aloud Voice", keywords: "lyla narration caramel voice automatic tone pauses phonon tts", category: .models),
        SearchEntry(id: "models-speed", sectionID: "model", title: "Speed & Accuracy models", keywords: "model instant fast light accurate fluid speech pro mini parakeet streaming download latency wer", category: .models),
        SearchEntry(id: "dictation-deliver", sectionID: "text", title: "Deliver text & auto-copy", keywords: "paste clipboard auto copy no text field focused restore trailing space", category: .dictation),
        SearchEntry(id: "dictation-live-typing", sectionID: "text", title: "Type as you speak & liquid ink shimmer", keywords: "live typing type as you speak stream real time realtime shimmer liquid ink animation caret glow cursor", category: .dictation),
        SearchEntry(id: "dictation-format", sectionID: "text", title: "Tidy up & local AI polish", keywords: "format filler words scratch that local ai polish lfm2.5 screen context learn edits corrections numbers digits dates currency dollars percent itn inverse text normalization", category: .dictation),
        SearchEntry(id: "dictation-voice-commands", sectionID: "voicecommands", title: "Voice commands", keywords: "voice command trigger phrase send message submit return shortcut undo clear", category: .dictation),
        SearchEntry(id: "dictation-autosend", sectionID: "autosend", title: "Auto-Send apps", keywords: "auto send return enter chat slack discord messages", category: .dictation),
        SearchEntry(id: "vocab-learned", sectionID: "learned", title: "Learned from your fixes", keywords: "learned corrections pronunciation fixes edits mishearing remember forget", category: .vocabulary),
        SearchEntry(id: "vocab-words", sectionID: "vocabulary", title: "Custom vocabulary", keywords: "vocabulary words names terms spelling jargon", category: .vocabulary),
        SearchEntry(id: "vocab-replace", sectionID: "replacements", title: "Text replacements", keywords: "replacements substitute phrase rewrite alias", category: .vocabulary),
        SearchEntry(id: "vocab-snippets", sectionID: "snippets", title: "Snippets", keywords: "snippets trigger expansion expand shortcut phrase boilerplate address signature iphone sync", category: .vocabulary),
        SearchEntry(id: "meetings-settings", sectionID: "meetings", title: "Meetings & diarization", keywords: "meeting capture online call room mic language hinglish multilingual exclude dictation diarization nemotron wespeaker mood emotion heatmap sensevoice noise denoise localvqe echo reverb cam++ campplus speaker matching embedder auto-identification sensitivity strict balanced relaxed voice id confidence unsure", category: .meetings),
        SearchEntry(id: "lyla", sectionID: "lyla", title: "LYLA assistant (Beta)", keywords: "ambient hey lyla hands-free hands free dictate wake word send message read screen narration custom commands semantic exact phrase trigger threshold script shortcut shell", category: .ambient),
        SearchEntry(id: "ambient-recording", sectionID: "ambient", title: "Always-On Ambient Recording", keywords: "ambient always on listening background capture conversations timeline airpods", category: .ambient),
        SearchEntry(id: "ambient-privacy", sectionID: "ambient", title: "Ambient privacy controls", keywords: "privacy mute snooze forget erase delete pause last 15 minutes hour episode", category: .ambient),
        SearchEntry(id: "ambient-defer", sectionID: "ambient", title: "Defer processing on low battery or high heat", keywords: "battery thermal heat low power defer postpone transcription energy", category: .ambient),
        SearchEntry(id: "ambient-alerts", sectionID: "ambient", title: "Headphones-on room alerts", keywords: "room alerts door knock doorbell phone ring alarm headphones airpods hud notify", category: .ambient),
        SearchEntry(id: "ambient-names", sectionID: "ambient", title: "Call names", keywords: "name call nickname someone calling my name alert", category: .ambient),
        SearchEntry(id: "ambient-loops", sectionID: "ambient", title: "Capture open loops & promises", keywords: "open loops promises commitments todo follow up remind tasks", category: .ambient),
        SearchEntry(id: "ambient-agents", sectionID: "ambient", title: "Share rolling 15m context with coding agents", keywords: "agent context recent.md coding agents claude codex share rolling 15 minutes", category: .ambient),
        SearchEntry(id: "meetings-nearby", sectionID: "nearby", title: "Nearby Yappers & Voice ID sync", keywords: "nearby yappers collab collaborative multi-mic multi mic voice id voiceprint sync trusted mac pairing code local network bonjour other macs auto-sync speakers shared rooms", category: .meetings),
        SearchEntry(id: "ai-skills", sectionID: "ai", title: "Coding agents & Yap Skill", keywords: "ai skill agents claude code codex cursor antigravity opencode gemini copilot windsurf cline roo goose kiro droid symlink global install custom", category: .ai),
        SearchEntry(id: "osmodive-control", sectionID: "osmodive", title: "Pilot computer control", keywords: "pilot computer control osmodive proxy api model local ollama lm studio claude codex accessibility screen recording right option", category: .osmodive),
        SearchEntry(id: "resources-timeline", sectionID: "resources", title: "Today’s resource usage timeline", keywords: "resources memory ram cpu usage timeline performance activity footprint peak idle compute history midnight today clear", category: .resources),
        SearchEntry(id: "general-stats", sectionID: "homeHeader", title: "Home stats header style", keywords: "stats summary header layout timeline figures cadence sentence waveform heatmap rhythm telemetry chapters tokens appearance home ribbon", category: .general),
        SearchEntry(id: "vibes-layout", sectionID: "vibesLayout", title: "Voice Vibes layout style", keywords: "vibes mood emotion layout style almanac portrait field instrument journal poster orbit spotlight appearance", category: .vibes),
        SearchEntry(id: "vibes-mood", sectionID: "vibesMood", title: "Mood analysis & rescan", keywords: "vibes mood model sensevoice emotion download rescan scan meetings analysis retag", category: .vibes),
        SearchEntry(id: "general-feedback", sectionID: "feedback", title: "Feedback & indicators", keywords: "hud floating pill indicator chip sounds clicks history privacy", category: .general),
        SearchEntry(id: "general-iphone", sectionID: "iphone", title: "iPhone Sync", keywords: "iphone ios phone sync pair pairing code pin tailscale wifi bonjour devices unpair dictations vocabulary snippets action button auto-paste autopaste paste", category: .general),
        SearchEntry(id: "general-iphone-compute", sectionID: "iphone", title: "Allow iPhone compute offload", keywords: "compute offload iphone remote ios phone transcription transcribe polish speech models local llm mac studio macbook", category: .general),
        SearchEntry(id: "general-updates", sectionID: "updates", title: "Software updates", keywords: "update release notes automatic check install version changelog change log what’s new whats new", category: .general),
        SearchEntry(id: "general-app", sectionID: "app", title: "App, login & files", keywords: "start login config json log data folder walkthrough onboarding", category: .general),
    ]

    private var trimmedSearch: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var searchMatches: [SearchEntry] {
        let q = trimmedSearch.lowercased()
        guard !q.isEmpty else { return [] }
        let tokens = q.split(separator: " ").map(String.init)
        return Self.searchCatalog.filter { entry in
            let hay = "\(entry.title) \(entry.keywords) \(entry.category.title)".lowercased()
            return tokens.allSatisfy { hay.contains($0) }
        }
    }

    private var matchingSectionIDs: Set<String> {
        Set(searchMatches.map(\.sectionID))
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar

            Rectangle()
                .fill(Surface.faintHairline(scheme))
                .frame(width: 0.5)

            GeometryReader { geo in
                let horizontalInset = max(0, (geo.size.width - 560) / 2)
                ScrollViewReader { proxy in
                    Form {
                        if !trimmedSearch.isEmpty {
                            let ids = matchingSectionIDs
                            if ids.isEmpty {
                                VStack(spacing: 8) {
                                    Image(systemName: "magnifyingglass")
                                        .font(.system(size: 22, weight: .light))
                                        .foregroundStyle(.tertiary)
                                    Text("No settings match “\(trimmedSearch)”")
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 48)
                                .listRowBackground(Color.clear)
                            } else {
                                if ids.contains("hotkey") { hotkeySection.id("hotkey") }
                                if ids.contains("storage") { ModelStorageSection(store: store).id("storage") }
                                if ids.contains("model") { modelSection.id("model") }
                                if ids.contains("localllm") { LocalLLMModelSection(store: store).id("localllm") }
                                if ids.contains("imggen") { LocalImageModelSection(store: store).id("imggen") }
                                if ids.contains("tts") { readAloudVoiceSection.id("tts") }
                                if ids.contains("text") { textSection.id("text") }
                                if ids.contains("voicecommands") { voiceCommandsSection.id("voicecommands") }
                                if ids.contains("autosend") { autoSendSection.id("autosend") }
                                if ids.contains("learned") { learnedSection.id("learned") }
                                if ids.contains("vocabulary") { vocabularySection.id("vocabulary") }
                                if ids.contains("replacements") { replacementsSection.id("replacements") }
                                if ids.contains("snippets") { snippetsSection.id("snippets") }
                                if ids.contains("meetings") { meetingsSection.id("meetings") }
                                if ids.contains("nearby") { NearbySettingsSection(store: store).id("nearby") }
                                if ids.contains("lyla") { LylaSettingsSection(store: store).id("lyla") }
                                if ids.contains("ambient") { ambientSection.id("ambient") }
                                if ids.contains("ai") { AISettingsSection(store: store).id("ai") }
                                if ids.contains("osmodive") { OsmoDiveSettingsSection(engine: store.osmoEngine).id("osmodive") }
                                if ids.contains("resources") { resourceTimelineSection.id("resources") }
                                if ids.contains("homeHeader") { homeSection.id("homeHeader") }
                                if ids.contains("vibesLayout") { vibesLayoutSection.id("vibesLayout") }
                                if ids.contains("vibesMood") { vibesMoodSection.id("vibesMood") }
                                if ids.contains("feedback") { feedbackSection.id("feedback") }
                                if ids.contains("iphone") { PhoneSyncSettingsSection(store: store).id("iphone") }
                                if ids.contains("updates") { updatesSection.id(Self.updatesAnchor) }
                                if ids.contains("app") { appSection.id("app") }
                            }
                        } else {
                            switch navigation.selectedCategory {
                            case .shortcuts:
                                hotkeySection.id("hotkey")
                            case .models:
                                ModelStorageSection(store: store).id("storage")
                                individualModelsDisclosureSection
                                if showIndividualModels || isIndividualModelAnchor(navigation.focusSettingsAnchor) {
                                    modelSection.id("model")
                                    LocalLLMModelSection(store: store).id("localllm")
                                    LocalImageModelSection(store: store).id("imggen")
                                    readAloudVoiceSection.id("tts")
                                }
                            case .dictation:
                                textSection.id("text")
                                voiceCommandsSection.id("voicecommands")
                                autoSendSection.id("autosend")
                            case .vocabulary:
                                if showsLearnedSection { learnedSection.id("learned") }
                                vocabularySection.id("vocabulary")
                                replacementsSection.id("replacements")
                                snippetsSection.id("snippets")
                            case .meetings:
                                meetingsSection.id("meetings")
                                NearbySettingsSection(store: store).id("nearby")
                            case .ambient:
                                LylaSettingsSection(store: store).id("lyla")
                                ambientSection.id("ambient")
                            case .vibes:
                                vibesLayoutSection.id("vibesLayout")
                                vibesMoodSection.id("vibesMood")
                            case .ai:
                                AISettingsSection(store: store).id("ai")
                            case .osmodive:
                                OsmoDiveSettingsSection(engine: store.osmoEngine).id("osmodive")
                            case .resources:
                                resourceTimelineSection.id("resources")
                            case .general:
                                homeSection.id("homeHeader")
                                feedbackSection.id("feedback")
                                PhoneSyncSettingsSection(store: store).id("iphone")
                                updatesSection.id(Self.updatesAnchor)
                                appSection.id("app")
                            }
                        }
                    }
                    .formStyle(.grouped)
                    .scrollContentBackground(.hidden)
                    .contentMargins(.horizontal, horizontalInset, for: .scrollContent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onAppear {
                        if isIndividualModelAnchor(navigation.focusSettingsAnchor) { showIndividualModels = true }
                        scrollToPendingSection(proxy)
                    }
                    .onChange(of: navigation.focusUpdatesPending) { scrollToPendingSection(proxy) }
                    .onChange(of: navigation.focusSettingsAnchor) {
                        if isIndividualModelAnchor(navigation.focusSettingsAnchor) { showIndividualModels = true }
                        scrollToPendingSection(proxy)
                    }
                }
            }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.tertiary)
                StablePlaceholderTextField(
                    placeholder: "Search",
                    text: $searchQuery,
                    font: .system(size: 12)
                )
                .onExitCommand { searchQuery = "" }
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear settings search")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5.5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Surface.control(scheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Surface.faintHairline(scheme), lineWidth: 0.5)
            )

            if !trimmedSearch.isEmpty {
                let matchedCategories = Set(searchMatches.map(\.category))
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(AppStore.SettingsCategory.allCases.filter { matchedCategories.contains($0) }) { category in
                        SettingsSidebarRow(
                            category: category,
                            selected: false,
                            badgeCount: nil,
                            showAttentionDot: false
                        ) {
                            store.selectedSettingsCategory = category
                            searchQuery = ""
                        }
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(AppStore.SettingsCategory.allCases) { category in
                        SettingsSidebarRow(
                            category: category,
                            selected: navigation.selectedCategory == category,
                            badgeCount: badgeCount(for: category),
                            showAttentionDot: showsAttentionDot(for: category)
                        ) {
                            navigation.selectedCategory = category
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 10)
        .frame(width: 168, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .topLeading)
    }

    private func badgeCount(for category: AppStore.SettingsCategory) -> Int? {
        switch category {
        case .vocabulary:
            let active = store.learned.filter { $0.status == .active }.count
            let total = store.config.vocabulary.count + store.config.replacements.count
                + store.config.snippets.count + active
            return total > 0 ? total : nil
        default:
            return nil
        }
    }

    private func showsAttentionDot(for category: AppStore.SettingsCategory) -> Bool {
        switch category {
        case .shortcuts:
            return store.fnKeyConflict || store.hotkeyError != nil
        case .vocabulary:
            return store.hasUnseenLearned
        case .general:
            switch store.updateStatus {
            case .available, .downloading, .installing, .waitingForIdle:
                return true
            default:
                return false
            }
        default:
            return false
        }
    }

    private static let updatesAnchor = "updates"

    private func scrollToPendingSection(_ proxy: ScrollViewProxy) {
        guard let target = store.prepareSettingsNavigation(search: &searchQuery) else { return }
        // After this layout pass, so the section has a place to scroll to.
        DispatchQueue.main.async {
            guard store.pendingSettingsSection == target else { return }
            withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(target, anchor: .top) }
            store.focusUpdatesPending = false
            store.focusSettingsAnchor = nil
        }
    }

    private var meetingsSection: some View {
        Section {
            Picker("Default capture mode", selection: Binding(
                get: { store.config.meetingCaptureAuto ? "auto" : store.config.meetingCaptureMode.rawValue },
                set: { choice in
                    store.updateConfig { cfg in
                        if choice == "auto" {
                            cfg.meetingCaptureAuto = true
                        } else if let mode = MeetingCaptureMode(rawValue: choice) {
                            cfg.meetingCaptureAuto = false
                            cfg.meetingCaptureMode = mode
                        }
                    }
                }
            )) {
                Text("Auto (Call Audio or Room Mic)").tag("auto")
                Text("Online Call (Mic + Call Audio)").tag(MeetingCaptureMode.dualChannel.rawValue)
                Text("Room Mic (Single Microphone)").tag(MeetingCaptureMode.singleMic.rawValue)
            }

            Picker("Transcription language", selection: Binding(
                get: { store.config.meetingLanguage },
                set: { lang in store.updateConfig { $0.meetingLanguage = lang } }
            )) {
                Text("Auto").tag(MeetingLanguageMode.auto)
                Text("English").tag(MeetingLanguageMode.english)
                Text("Hinglish / Multilingual").tag(MeetingLanguageMode.multilingual)
            }

            Toggle(isOn: binding(\.meetingExcludeDictation)) {
                Text("Keep my dictations out of transcripts")
                Text("Automatically excludes words you dictate with \(store.hotkeyDisplay) during a meeting.")
            }

            LabeledContent {
                if store.meetingModelsReady {
                    Label("Ready", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.green)
                } else if store.isSettingUpMeetingModels {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(store.meetingSetupMessage ?? "Downloading…")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Button("Download Models") {
                        store.onSetupMeetingModels?()
                    }
                    .buttonStyle(MatteButtonStyle())
                }
            } label: {
                Text("Speaker diarization models")
                Text("NVIDIA Nemotron 3 + WeSpeaker voiceprints run locally on this Mac.")
            }

            Picker(selection: Binding(
                get: { store.config.speakerMatchSensitivity },
                set: { choice in store.updateConfig { $0.speakerMatchSensitivity = choice } }
            )) {
                ForEach(SpeakerMatchSensitivity.allCases, id: \.self) { level in
                    Text(level.label).tag(level)
                }
            } label: {
                Text("Speaker auto-identification sensitivity")
                Text(speakerMatchSensitivityNote)
            }

            Toggle(isOn: binding(\.meetingBrief)) {
                Text("Write a brief when a meeting ends")
                Text("Adds a summary, decisions, open questions, and action items to the side panel using the on-device model. Skipped when an agent has already written panels.")
            }

            BriefReminderSettings(store: store)

            Picker(selection: Binding(get: { store.config.meetingQuestionSearch }, set: { mode in
                store.updateConfig { $0.meetingQuestionSearch = mode }
            })) {
                Text("Off").tag(MeetingQuestionMode.off)
                Text("On device").tag(MeetingQuestionMode.local)
                Text("Web on click").tag(MeetingQuestionMode.onClick)
            } label: {
                Text("Live search for meeting questions · Beta")
                Text("Looks for English questions from any speaker in live captions. Uses your local answer settings. Web searches require a click. Excludes Nearby rooms and saved conversations.")
            }

            Toggle(isOn: enhancementBinding(\.meetingEmotionHeatmap, model: .senseVoice)) {
                Text("Show the mood of each turn on the timeline")
                Text("Marks upbeat, excited, heated, and reflective moments with SenseVoice, on this Mac.")
            }
            if store.config.meetingEmotionHeatmap {
                enhancementModelRow(.senseVoice, title: "Mood model")
            }

            Toggle(isOn: enhancementBinding(\.meetingDenoiseBeforeTranscribe, model: .localVqe)) {
                Text("Clean noisy room audio before transcribing (LocalVQE)")
                Text("Removes hum, echo, and reverb before finding speakers and words. Your recording stays untouched.")
            }
            if store.config.meetingDenoiseBeforeTranscribe {
                enhancementModelRow(.localVqe, title: "Noise cleanup model")
            }

            Picker(selection: Binding(
                get: { MeetingSpeakerEmbedderChoice(configValue: store.config.meetingSpeakerEmbedder) },
                set: { choice in
                    store.updateConfig { $0.meetingSpeakerEmbedder = choice.rawValue }
                    if choice == .campplus { store.downloadEnhancementModel(.campPlus) }
                }
            )) {
                Text("Auto").tag(MeetingSpeakerEmbedderChoice.auto)
                Text("CAM++ + WeSpeaker").tag(MeetingSpeakerEmbedderChoice.campplus)
                Text("WeSpeaker only").tag(MeetingSpeakerEmbedderChoice.wespeaker)
            } label: {
                Text("Speaker matching in long meetings")
                Text("CAM++ double-checks who is who across 10-minute slices. Saved Voice IDs are not affected.")
            }
            if MeetingSpeakerEmbedderChoice(configValue: store.config.meetingSpeakerEmbedder) != .wespeaker {
                enhancementModelRow(.campPlus, title: "CAM++ speaker model", optional: true)
            }

            LabeledContent {
                FlowLayout(spacing: 5) {
                    ForEach(MeetingRetentionManager.diskBudgetOptionsGB, id: \.self) { gb in
                        let selected = abs(store.config.meetingStorageBudgetGB - gb) < 0.05
                        Button(gb >= 1 ? "\(Int(gb)) GB" : String(format: "%.1f GB", gb)) {
                            store.updateConfig { $0.meetingStorageBudgetGB = gb }
                            store.onEnforceStoragePolicy?()
                        }
                        .buttonStyle(ChipButtonStyle(selected: selected))
                    }
                }
            } label: {
                Text("Audio storage limit")
                Text(storageMeterText)
            }

            LabeledContent {
                FlowLayout(spacing: 5) {
                    ForEach([(0, "Forever"), (30, "30 days"), (90, "90 days")], id: \.0) { days, label in
                        let selected = store.config.meetingAudioRetentionDays == days
                        Button(label) {
                            store.updateConfig { $0.meetingAudioRetentionDays = days }
                            store.onEnforceStoragePolicy?()
                        }
                        .buttonStyle(ChipButtonStyle(selected: selected))
                    }
                }
            } label: {
                Text("Keep meeting audio")
                Text("Transcripts, notes, moments, and waveforms stay searchable even after old audio is evicted. Pinned meetings are never evicted.")
            }
        } header: {
            Text("Meetings")
        }
    }

    /// `Settings → Ambient`: every Always-On Ambient control, split out of Meetings.
    private var ambientSection: some View {
        Section {
            Toggle(isOn: binding(\.ambientEnabled)) {
                Text("Always-On Ambient Recording")
                Text(ambientSubtitleText)
            }

            if store.config.ambientEnabled {
                LabeledContent {
                    HStack(spacing: 6) {
                        let isMuted: Bool = {
                            if case .privacyMuted = store.ambientSnapshot.phase { return true }
                            return false
                        }()
                        Button(isMuted ? "Resume Listening" : "Privacy Mute") {
                            store.onSetAmbientPrivacyMute?(!isMuted, nil)
                        }
                        .buttonStyle(MatteButtonStyle())

                        Menu("Snooze") {
                            Button("15 minutes") { store.onSetAmbientPrivacyMute?(true, 15 * 60) }
                            Button("1 hour") { store.onSetAmbientPrivacyMute?(true, 60 * 60) }
                            Button("Until tomorrow 8 AM") {
                                store.onSetAmbientPrivacyMute?(true, Self.secondsUntilTomorrow8AM())
                            }
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()

                        Menu("Forget") {
                            Button("Last 15 minutes") { store.onForgetAmbient?(.last15Minutes) }
                            Button("Last hour") { store.onForgetAmbient?(.lastHour) }
                            Button("Current episode") { store.onForgetAmbient?(.currentEpisode) }
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                } label: {
                    Text("Ambient privacy controls")
                    Text(store.ambientSnapshot.phase.label)
                }

                AmbientVaultSettingsRow(store: store)

                Toggle(isOn: binding(\.broadcastAmbientPresence)) {
                    Text("Let nearby Yappers know when Ambient is listening")
                    Text("Advertises your active Ambient listening over local Wi-Fi so people near you can mute their own voice in one click.")
                }

                Toggle(isOn: binding(\.ambientDeferOnBatteryThermal)) {
                    Text("Defer processing on low battery or high heat")
                    Text("Keeps capturing audio while postponing background transcription until plugged in or cool.")
                }

                AmbientSearchSettings(store: store)

                Toggle(isOn: binding(\.ambientRoomAlerts)) {
                    Text("Headphones-on room alerts")
                    Text("Shows a quiet HUD alert for door knocks, phone rings, alarms, and someone calling your name while AirPods stay full quality.")
                }

                if store.config.ambientRoomAlerts {
                    LabeledContent {
                        TextField(
                            "Names",
                            text: Binding(
                                get: { store.config.ambientAlertNames },
                                set: { value in store.updateConfig { $0.ambientAlertNames = value } }
                            ),
                            prompt: Text(store.selfVoiceProfile?.name ?? store.config.resolvedCollabDisplayName)
                        )
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 200)
                    } label: {
                        Text("Call names")
                        Text("Your Voice ID name is included automatically. Add extra nicknames separated by commas.")
                    }
                }

                Toggle(isOn: binding(\.ambientExtractOpenLoops)) {
                    Text("Capture open loops & promises")
                    Text("Automatically surfaces commitments like “I’ll send…” or “Remind me to…” on Home with jump-to-audio.")
                }

                Toggle(isOn: binding(\.ambientAgentContext)) {
                    Text("Share rolling 15m context with coding agents")
                    Text("Writes the last 15 minutes of ambient speech to ~/.yap/ambient/recent.md. Immediately scrubbed on Privacy Mute or Forget.")
                }
            }
        } header: {
            Text("Ambient")
        }
    }

    private var ambientSubtitleText: String {
        if store.config.ambientEnabled, !store.ambientSnapshot.routeReason.isEmpty {
            return "\(store.ambientSnapshot.phase.label) · \(store.ambientSnapshot.routeReason)"
        }
        return "Continuously listens for speech locally (0 bytes written during silence) while keeping AirPods in high-quality audio."
    }

    private var storageMeterText: String {
        let stats = store.meetingStorageStats
        let used = ByteCountFormatter.string(fromByteCount: stats.totalBytes, countStyle: .file)
        let budget = store.config.meetingStorageBudgetGB
        let budgetStr = budget >= 1 ? "\(Int(budget)) GB" : String(format: "%.1f GB", budget)
        let countLabel = stats.sessionCount == 1 ? "1 meeting" : "\(stats.sessionCount) meetings"
        if stats.pinnedCount > 0 {
            return "\(used) of \(budgetStr) used · \(countLabel) (\(stats.pinnedCount) pinned)"
        }
        return "\(used) of \(budgetStr) used · \(countLabel)"
    }

    private static func secondsUntilTomorrow8AM() -> TimeInterval {
        let cal = Calendar.current
        let now = Date()
        guard let tomorrow = cal.date(byAdding: .day, value: 1, to: now),
              let target = cal.date(bySettingHour: 8, minute: 0, second: 0, of: tomorrow)
        else { return 12 * 3600 }
        return max(300, target.timeIntervalSince(now))
    }

    private var hotkeySection: some View {
        Section {
            let hotkeys = store.config.hotkeys
            LabeledContent {
                HotkeyKeysField(
                    keys: hotkeys.map { (try? HotkeySpec.parse($0))?.displayName ?? $0 },
                    rawSpecs: hotkeys,
                    canAdd: store.canAddHotkey,
                    onSuspend: { store.onSuspendHotkey?($0) },
                    onRecorded: { spec, index in store.setHotkey(spec, at: index) },
                    onRemove: { store.removeHotkey(at: $0) }
                )
            } label: {
                Text(hotkeys.count > 1 ? "Dictation keys" : "Dictation key")
                if store.config.mode == .hold {
                    Text("Double-tap to turn on hands-free")
                }
            }

            LabeledContent("Presets") {
                FlowLayout(spacing: 5) {
                    ForEach(presets, id: \.spec) { preset in
                        let selected = store.hasHotkey(preset.spec)
                        Button(preset.label) {
                            store.toggleHotkey(preset.spec)
                        }
                        .buttonStyle(ChipButtonStyle(selected: selected))
                        .disabled(selected ? hotkeys.count <= 1 : !store.canAddHotkey)
                    }
                }
            }

            Picker("Trigger", selection: Binding(
                get: { store.config.mode },
                set: { mode in store.updateConfig { $0.mode = mode } }
            )) {
                ForEach(Config.Mode.allCases, id: \.self) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            LabeledContent {
                HotkeyKeysField(
                    keys: store.meetingHotkeyDisplay.map { [$0] } ?? [],
                    rawSpecs: store.config.meetingHotkey.map { [$0] } ?? [],
                    canAdd: store.meetingHotkeyDisplay == nil,
                    allowEmpty: true,
                    emptyAddLabel: "Set shortcut…",
                    onSuspend: { store.onSuspendHotkey?($0) },
                    onRecorded: { spec, _ in store.setMeetingHotkey(spec) },
                    onRemove: { _ in store.clearMeetingHotkey() }
                )
            } label: {
                Text("Meeting toggle")
                Text("Start or stop recording a meeting from any app")
            }

            LabeledContent {
                HotkeyKeysField(
                    keys: store.meetingBookmarkHotkeyDisplay.map { [$0] } ?? [],
                    rawSpecs: store.config.meetingBookmarkHotkey.map { [$0] } ?? [],
                    canAdd: store.meetingBookmarkHotkeyDisplay == nil,
                    allowEmpty: true,
                    emptyAddLabel: "Set shortcut…",
                    onSuspend: { store.onSuspendHotkey?($0) },
                    onRecorded: { spec, _ in store.setMeetingMomentHotkey(spec, note: false) },
                    onRemove: { _ in store.clearMeetingMomentHotkey(note: false) }
                )
            } label: {
                Text("Bookmark moment")
                Text("Pin the clock while recording, without leaving your app")
            }

            LabeledContent {
                HotkeyKeysField(
                    keys: store.meetingNoteHotkeyDisplay.map { [$0] } ?? [],
                    rawSpecs: store.config.meetingNoteHotkey.map { [$0] } ?? [],
                    canAdd: store.meetingNoteHotkeyDisplay == nil,
                    allowEmpty: true,
                    emptyAddLabel: "Set shortcut…",
                    onSuspend: { store.onSuspendHotkey?($0) },
                    onRecorded: { spec, _ in store.setMeetingMomentHotkey(spec, note: true) },
                    onRemove: { _ in store.clearMeetingMomentHotkey(note: true) }
                )
            } label: {
                Text("Bookmark + note")
                Text("Pin the clock and type a quick note while recording")
            }

            LabeledContent {
                HotkeyKeysField(
                    keys: store.readClipboardHotkeyDisplay.map { [$0] } ?? [],
                    rawSpecs: store.config.readClipboardHotkey.map { [$0] } ?? [],
                    canAdd: store.readClipboardHotkeyDisplay == nil,
                    allowEmpty: true,
                    emptyAddLabel: "Set shortcut…",
                    onSuspend: { store.onSuspendHotkey?($0) },
                    onRecorded: { spec, _ in store.setReadClipboardHotkey(spec) },
                    onRemove: { _ in store.clearReadClipboardHotkey() }
                )
            } label: {
                Text("Read aloud")
                Text("Read selected text (or clipboard) aloud, or stop if already speaking")
            }

            LabeledContent {
                HotkeyKeysField(
                    keys: store.speakImageHotkeyDisplay.map { [$0] } ?? [],
                    rawSpecs: store.config.speakImageHotkey.map { [$0] } ?? [],
                    canAdd: store.speakImageHotkeyDisplay == nil,
                    allowEmpty: true,
                    emptyAddLabel: "Set shortcut…",
                    onSuspend: { store.onSuspendHotkey?($0) },
                    onRecorded: { spec, _ in store.setSpeakImageHotkey(spec) },
                    onRemove: { _ in store.clearSpeakImageHotkey() }
                )
            } label: {
                Text("Speak an image")
                Text("Speak a visual idea and render a 512×512 local FLUX.2-Klein image")
            }

            LabeledContent {
                VStack(alignment: .trailing, spacing: 6) {
                    HotkeyKeysField(
                        keys: store.recapHotkeyDisplay.map { [$0] } ?? [],
                        rawSpecs: store.config.recapHotkey.map { [$0] } ?? [],
                        canAdd: store.recapHotkeyDisplay == nil,
                        allowEmpty: true,
                        emptyAddLabel: "Set shortcut…",
                        onSuspend: { store.onSuspendHotkey?($0) },
                        onRecorded: { spec, _ in store.setRecapHotkey(spec) },
                        onRemove: { _ in store.clearRecapHotkey() }
                    )
                    Picker("Default window", selection: Binding(
                        get: { Config.clampedRecapWindowMinutes(store.config.recapWindowMinutes) },
                        set: { store.setRecapWindowMinutes($0) }
                    )) {
                        ForEach(Config.allowedRecapWindows, id: \.self) { minutes in
                            Text("\(minutes) min").tag(minutes)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    .frame(width: 174)
                }
            } label: {
                Text("Quick Catch-Up")
                Text("Summarize what happened in Ambient or your active meeting over the last 5, 10, or 15 minutes. Supports single or double tap/click.")
            }
        } header: {
            Text("Hotkey")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if let error = store.hotkeyError {
                    footnote(error, color: .red)
                } else if store.fnKeyConflict {
                    footnote("macOS is also using the fn key. Set “Press 🌐 key to” to Do Nothing in Keyboard settings.")
                } else if store.config.mode == .hold && store.hotkeyIsModifierOnly {
                    footnote("Tapping Space while holding \(store.hotkeyDisplay) also turns on hands-free. Esc cancels a take.")
                } else if store.config.mode == .hold {
                    footnote("Esc cancels a take.")
                }
                if !store.canAddHotkey {
                    footnote("Yap listens for up to \(Config.maxHotkeys) keys. Remove one to add another.")
                }
            }
        }
    }

    private func isIndividualModelAnchor(_ anchor: String?) -> Bool {
        guard let anchor else { return false }
        return anchor == "model" || anchor == "localllm" || anchor == "imggen" || anchor == "tts"
    }

    private var individualModelsDisclosureSection: some View {
        let isExpanded = showIndividualModels || isIndividualModelAnchor(store.focusSettingsAnchor)
        return Section {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    showIndividualModels.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 12, alignment: .center)
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text("Individual Models")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text("Fine-grained controls for dictation ASR, local LLM, album art, Read Aloud voices, and background music")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 6)
                    Text(isExpanded ? "Hide" : "Show")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var modelSection: some View {
        Section {
            let _ = store.modelCacheStamp
            let selectedOther = ModelID.otherModels.contains { $0.rawValue == store.config.model }
            ForEach(ModelID.speedPresets, id: \.self) { model in
                ModelRow(
                    model: model,
                    cacheStamp: store.modelCacheStamp,
                    showUnderlyingModelName: true,
                    selected: store.config.model == model.rawValue,
                    ready: store.state.modelReady,
                    failed: store.state.error != nil && !store.state.modelReady,
                    phase: store.state.phase,
                    measured: store.modelMeasuredStats[model.rawValue]
                ) {
                    store.selectModel(model)
                }
            }

            VStack(alignment: .leading, spacing: 0) {
                let isExpanded = showMoreModels || selectedOther
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        showMoreModels.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .frame(width: 12, alignment: .center)
                        Text("More models")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text("\(ModelID.otherModels.count)")
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.primary.opacity(0.06)))
                        Spacer(minLength: 4)
                    }
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if isExpanded {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(ModelID.otherModels, id: \.self) { model in
                            ModelRow(
                                model: model,
                                cacheStamp: store.modelCacheStamp,
                                showUnderlyingModelName: false,
                                selected: store.config.model == model.rawValue,
                                ready: store.state.modelReady,
                                failed: store.state.error != nil && !store.state.modelReady,
                                phase: store.state.phase,
                                measured: store.modelMeasuredStats[model.rawValue]
                            ) {
                                store.selectModel(model)
                            }
                        }
                    }
                    .padding(.top, 6)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        } header: {
            Text("Speed & Accuracy")
        } footer: {
            footnote("Models run locally on Apple Silicon. Speed shows warm key-up → paste latency; accuracy comes from Yap's multi-accent benchmark & Open ASR. Switching takes effect straight away.")
        }
    }

    private var readAloudVoiceSection: some View {
        let activeEngine = TTSEngineID(rawValue: store.config.ttsEngine) ?? .phonon
        return Section {
            Picker(selection: Binding(
                get: { activeEngine },
                set: { engine in
                    store.updateConfig { cfg in
                        cfg.ttsEngine = engine.rawValue
                        if !engine.supportsEmotion { cfg.ttsEmotion = nil }
                        if engine.speakers.isEmpty {
                            cfg.ttsSpeaker = nil
                        } else if let canonical = engine.canonicalSpeaker(cfg.ttsSpeaker) {
                            cfg.ttsSpeaker = canonical
                        } else if cfg.ttsSpeaker != nil {
                            cfg.ttsSpeaker = engine.defaultSpeaker
                        }
                        if let lang = cfg.ttsLanguage, !engine.languages.contains(lang.lowercased()) {
                            cfg.ttsLanguage = engine.languages.first
                        } else if !engine.supportsLanguageChoice {
                            cfg.ttsLanguage = nil
                        }
                    }
                }
            )) {
                ForEach(TTSEngineID.allCases, id: \.self) { engine in
                    Text(engine.displayName).tag(engine)
                }
            } label: {
                Text("Voice engine")
                Text(activeEngine.summary)
            }

            if activeEngine == .caramel {
                CaramelVoiceRow()
                Toggle(isOn: binding(\.caramelAutomaticDelivery)) {
                    Text("Automatic tone and pauses")
                    Text("Keeps a brisk, conversational pace with brief pauses at changes of thought. Also applies to LYLA narration.")
                }
            }

            if activeEngine.supportsEmotion {
                Picker(selection: Binding(
                    get: { store.config.ttsEmotion?.lowercased() ?? "neutral" },
                    set: { emo in
                        store.updateConfig { $0.ttsEmotion = (emo == "neutral" ? nil : emo) }
                    }
                )) {
                    ForEach(activeEngine.emotions, id: \.self) { emo in
                        Text(emo.capitalized).tag(emo)
                    }
                } label: {
                    Text("Emotion")
                    Text("Expressive delivery tone for NeuTTS-2E.")
                }
            }

            if !activeEngine.speakers.isEmpty {
                Picker(selection: Binding(
                    get: {
                        activeEngine.canonicalSpeaker(store.config.ttsSpeaker)
                            ?? activeEngine.defaultSpeaker
                            ?? activeEngine.speakers[0]
                    },
                    set: { spk in
                        store.updateConfig { $0.ttsSpeaker = activeEngine.canonicalSpeaker(spk) ?? spk }
                    }
                )) {
                    ForEach(activeEngine.speakers, id: \.self) { spk in
                        Text(activeEngine.speakerDisplayName(spk)).tag(spk)
                    }
                } label: {
                    Text("Voice")
                    Text("Built-in speaker preset for \(activeEngine.displayName).")
                }
            }

            if activeEngine.supportsLanguageChoice {
                Picker(selection: Binding(
                    get: { store.config.ttsLanguage?.lowercased() ?? "en" },
                    set: { lang in
                        store.updateConfig { $0.ttsLanguage = lang }
                    }
                )) {
                    ForEach(activeEngine.languages, id: \.self) { lang in
                        Text(lang.uppercased()).tag(lang)
                    }
                } label: {
                    Text("Language")
                    Text("Spoken language code for \(activeEngine.displayName).")
                }
            }

            LabeledContent {
                Button("Test voice") {
                    store.onTestTTSVoice?()
                }
                .buttonStyle(MatteButtonStyle())
            } label: {
                Text("Preview")
                Text("Reads a short sample using the selected local voice.")
            }

            Toggle(isOn: binding(\.narrationMusic)) {
                Text("Background music for long narration")
                Text("Gently fades in around 8–10 s on narrations over 20 s. Runs on GPU so voice stays instant.")
            }

            if store.config.narrationMusic {
                Picker(selection: Binding(
                    get: { NarrationMusicLevel(configValue: store.config.narrationMusicLevel) },
                    set: { level in
                        store.updateConfig { $0.narrationMusicLevel = level.rawValue }
                    }
                )) {
                    ForEach(NarrationMusicLevel.allCases) { level in
                        Text(level.displayName).tag(level)
                    }
                } label: {
                    Text("Music level")
                    Text("Calibrated for speech clarity and gentle ducking while speaking.")
                }

                NarrationMusicModelRow()
            }
        } header: {
            Text("Read Aloud Voice")
        } footer: {
            footnote(activeEngine == .caramel
                ? "Used for Read Aloud, Narrate screen and saved voice messages. Review important names and numbers. Use `yap speak --tts-engine caramel` from the command line."
                : "Used by your Read Aloud shortcut. Dense markdown and code are automatically reworded for natural speech on-device.")
        }
    }

    private var textSection: some View {
        Section("Text") {
            Picker(selection: Binding(
                get: { store.config.paste },
                set: { paste in store.updateConfig { $0.paste = paste } }
            )) {
                Text("Automatically").tag(Config.Paste.auto)
                Text("Always Paste").tag(Config.Paste.always)
                Text("Clipboard Only").tag(Config.Paste.clipboard)
            } label: {
                Text("Deliver text")
                Text(deliveryNote)
            }

            if store.config.paste == .auto {
                Toggle(isOn: binding(\.autoCopyWhenNoField)) {
                    Text("Auto-copy when no text field is focused")
                    Text("When off, leaves your clipboard untouched and shows a Copy button on the pill.")
                }
            }

            Toggle(isOn: binding(\.liveTypeAsYouSpeak)) {
                Text("Type as you speak")
                Text("Streams stabilized words live into the focused field while you hold the hotkey without touching your clipboard.")
            }
            .disabled(store.config.paste == .clipboard)

            if store.config.liveTypeAsYouSpeak && store.config.paste != .clipboard {
                Toggle(isOn: binding(\.typingShimmerAnimation)) {
                    Text("Liquid ink shimmer while typing")
                    Text("Sweeps a subtle golden-amber light wave across each newly typed word.")
                }
            }

            Toggle(isOn: binding(\.format)) {
                Text("Tidy up what I say")
                Text("Drops filler words, follows “new line” and “scratch that”, and numbers spoken lists.")
            }
            Toggle(isOn: binding(\.enableITN)) {
                Text("Write amounts and dates as digits")
                Text("“Five dollars and fifty cents” becomes $5.50. Code, file names, and links stay as you said them.")
            }
            .disabled(!store.config.format)
            Toggle(isOn: binding(\.localPolish)) {
                Text("Polish & format with local AI")
                Text(localPolishNote)
            }
            Toggle(isOn: binding(\.screenContext)) {
                Text("Use what’s on screen")
                Text("Reads the names and terms in front of you, so they come out spelled right.")
            }
            Toggle(isOn: binding(\.learnFromEdits)) {
                Text("Learn from my corrections")
                Text("Notices quick fixes you make after pasting and remembers them. Review them in Vocabulary.")
            }
            Toggle("Add a space after each dictation", isOn: binding(\.trailingSpace))
            Toggle("Put my clipboard back after pasting", isOn: binding(\.restoreClipboard))
        }
    }

    private var localPolishNote: String {
        if store.rewriteEngineAvailable {
            return "Uses your on-device MLX model (Settings → Models) for grammar, self-correction, and app-aware tone — runs speculatively while you finish speaking (~0–16 ms at key-up)."
        }
        return "No local language model is available in this build. Falls back cleanly to standard formatting."
    }

    private var deliveryNote: String {
        switch store.config.paste {
        case .auto:
            return store.config.autoCopyWhenNoField
                ? "Pastes into text fields, and copies when nothing is being edited."
                : "Pastes into text fields, and offers a Copy button when nothing is being edited."
        case .always: return "Presses ⌘V wherever you are."
        case .clipboard: return "Copies, and leaves the pasting to you."
        }
    }

    private var resourceTimelineSection: some View {
        ResourceTimelineSection(
            monitor: store.resourcePreviewMonitor ?? ResourceUsageMonitor.shared,
            referenceNow: store.resourcePreviewNow,
            isPreview: store.resourcePreviewMonitor != nil
        )
    }

    private var homeSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { store.showsHomeStats },
                set: { store.setShowsHomeStats($0) }
            )) {
                Text("Show today’s summary")
                Text("Words, dictations, and meetings above your lists on Home.")
            }
            HomeStatsStylePicker(
                selection: Binding(
                    get: { store.homeStatsStyle },
                    set: { store.setHomeStatsStyle($0) }
                )
            )
            .disabled(!store.showsHomeStats)
            .opacity(store.showsHomeStats ? 1 : 0.45)
        } header: {
            Text("Home")
        }
    }

    private var speakerMatchSensitivityNote: String {
        switch store.config.speakerMatchSensitivity {
        case .strict:
            return "Names a saved voice only on a very close match. Likely matches show the name with a ? to confirm."
        case .balanced:
            return "Names a saved voice on a close match. Likely matches show the name with a ? to confirm."
        case .relaxed:
            return "Names saved voices readily, also in far-field rooms. Faint matches show the name with a ? to confirm."
        }
    }

    private var vibesLayoutSection: some View {
        Section {
            VibeLayoutStylePicker(
                selection: Binding(
                    get: { store.vibeLayoutStyle },
                    set: { store.setVibeLayoutStyle($0) }
                )
            )
        } header: {
            Text("Voice Vibes")
        } footer: {
            Text("Choose how your mood & chill insights are presented in the Vibes tab.")
        }
    }

    /// The SenseVoice mood model behind Voice Vibes: its download while missing, and a rescan of
    /// every saved meeting once it is on this Mac.
    private var vibesMoodSection: some View {
        Section {
            enhancementModelRow(.senseVoice, title: "Mood model")
            if store.enhancementModelState(.senseVoice).isReady {
                LabeledContent {
                    Button(store.vibeScanInProgress ? "Rescanning…" : "Rescan meetings for mood") {
                        store.scanUntaggedMeetingsForMood(forceRescan: true)
                    }
                    .buttonStyle(MatteButtonStyle())
                    .disabled(store.vibeScanInProgress)
                } label: {
                    Text("Mood model")
                    Text(store.vibeScanStatus ?? "SenseVoice is ready on this Mac.")
                }
            }
        } header: {
            Text("Mood Analysis")
        } footer: {
            Text("Mood is read on this Mac from the sound of each turn. A rescan re-reads every saved meeting.")
        }
    }

    private var feedbackSection: some View {
        Section("Feedback") {
            Toggle(isOn: binding(\.hud)) {
                Text("Show floating indicators")
                Text("Shows the dictation pill and the draggable meeting recording chip.")
            }
            Toggle("Play sounds", isOn: binding(\.sounds))
            Toggle(isOn: binding(\.history)) {
                Text("Keep a history")
                Text("Saved on this Mac only.")
            }
        }
    }

    private var voiceCommandsSection: some View {
        Section {
            Toggle(isOn: binding(\.voiceCommandsEnabled)) {
                Text("Enable voice commands")
                Text("Say a trigger phrase at the end of a dictation (e.g. “send message”) to trigger an action instead of typing it.")
            }

            if store.config.voiceCommandsEnabled {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        TextField("Phrase", text: $newVoiceCommandPhrase, prompt: Text("When Yap hears at end (e.g. send message)"))
                            .labelsHidden()
                            .onSubmit { addVoiceCommand() }

                        Picker("Action", selection: $newVoiceCommandAction) {
                            ForEach(VoiceCommandRule.Action.allCases, id: \.self) { action in
                                Text(action.label).tag(action)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 170)

                        Button("Add") { addVoiceCommand() }
                            .disabled(!canAddVoiceCommand)
                    }

                    if newVoiceCommandAction == .keyCombo {
                        HStack(spacing: 8) {
                            Text("Shortcut:")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                            TextField("Shortcut", text: $newVoiceCommandShortcut, prompt: Text("e.g. cmd+return, cmd+shift+p, tab"))
                                .labelsHidden()
                                .onSubmit { addVoiceCommand() }
                        }
                    }
                }

                ForEach(store.config.voiceCommands) { rule in
                    HStack(spacing: 8) {
                        Toggle("", isOn: Binding(
                            get: { rule.enabled },
                            set: { enabled in
                                store.updateConfig { cfg in
                                    if let idx = cfg.voiceCommands.firstIndex(where: { $0.id == rule.id }) {
                                        cfg.voiceCommands[idx].enabled = enabled
                                    }
                                }
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.checkbox)

                        Text("“\(rule.phrase)”")
                            .foregroundStyle(rule.enabled ? .primary : .secondary)
                            .lineLimit(1)

                        Image(systemName: "arrow.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.tertiary)

                        Text(rule.action == .keyCombo && !(rule.shortcut ?? "").isEmpty
                            ? (rule.shortcut ?? rule.action.label)
                            : rule.action.label)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        RemoveButton(label: "Remove \(rule.phrase)") {
                            store.updateConfig { cfg in
                                cfg.voiceCommands.removeAll { $0.id == rule.id }
                            }
                        }
                    }
                }
            }
        } header: {
            Text("Voice Commands")
        } footer: {
            footnote("Matches only at the end of a dictation (or spoken on its own) so phrases inside normal sentences stay untouched.")
        }
    }

    private var canAddVoiceCommand: Bool {
        let phrase = newVoiceCommandPhrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !phrase.isEmpty else { return false }
        if newVoiceCommandAction == .keyCombo {
            return ShortcutKeyParser.parse(newVoiceCommandShortcut) != nil
        }
        return true
    }

    private func addVoiceCommand() {
        let phrase = newVoiceCommandPhrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !phrase.isEmpty else { return }
        let shortcut = newVoiceCommandAction == .keyCombo
            ? newVoiceCommandShortcut.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        if newVoiceCommandAction == .keyCombo, ShortcutKeyParser.parse(shortcut) == nil { return }

        store.updateConfig { cfg in
            cfg.voiceCommands.removeAll { $0.phrase.caseInsensitiveCompare(phrase) == .orderedSame }
            cfg.voiceCommands.append(VoiceCommandRule(
                phrase: phrase,
                action: newVoiceCommandAction,
                shortcut: shortcut,
                enabled: true
            ))
        }
        newVoiceCommandPhrase = ""
        newVoiceCommandShortcut = ""
    }

    private var autoSendSection: some View {
        Section {
            Toggle("In every app", isOn: Binding(
                get: { store.config.sendApps.contains("*") },
                set: { enabled in
                    store.updateConfig { config in
                        config.sendApps.removeAll { $0 == "*" }
                        if enabled { config.sendApps.append("*") }
                    }
                }
            ))

            ForEach(store.config.sendApps.filter { $0 != "*" }, id: \.self) { bundleID in
                AutoSendAppRow(bundleID: bundleID) {
                    store.updateConfig { $0.sendApps.removeAll { $0 == bundleID } }
                }
            }

            Button("Add an App…") { pickAutoSendApp() }
        } header: {
            Text("Auto-Send")
        } footer: {
            footnote("Presses Return after pasting, so what you say in a chat is sent.")
        }
    }

    private var showsLearnedSection: Bool {
        !store.learned.isEmpty || store.config.learnFromEdits
    }

    private var learnedSection: some View {
        Section {
            if store.learned.isEmpty {
                Text("Fix a word after Yap types it, and Yap will remember it.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(store.learned) { entry in
                    LearnedRow(
                        entry: entry,
                        onEdit: { editingLearned = entry },
                        onAlways: { store.onPromoteLearned?(entry.id) },
                        onForget: { store.onForgetLearned?(entry.id) })
                }
            }
            Toggle(isOn: binding(\.learnFromEdits)) {
                Text("Learn from my edits")
                Text("Stays on this Mac.")
            }
        } header: {
            Text("Learned from your fixes")
        } footer: {
            HStack(alignment: .firstTextBaseline) {
                footnote("Names and spellings apply everywhere. Sound-alike words apply only in context.")
                Spacer(minLength: 12)
                if !store.learned.isEmpty {
                    Button("Forget All…") { confirmForgetAllLearned = true }
                        .buttonStyle(.link)
                        .font(.system(size: 11))
                        .confirmationDialog(
                            "Forget everything Yap learned from your fixes?", isPresented: $confirmForgetAllLearned
                        ) {
                            Button("Forget All", role: .destructive) { store.onForgetAllLearned?() }
                        } message: {
                            Text("Yap won’t learn these same fixes again on its own.")
                        }
                }
            }
        }
        .sheet(item: $editingLearned) { entry in
            LearnedCorrectionEditor(entry: entry) { heard, intended in
                guard let edit = store.onEditLearned else { throw LearnedStore.EditError.missing }
                try edit(entry.id, heard, intended)
            }
        }
        .onAppear { store.markLearnedSeen() }
        .onChange(of: store.hasUnseenLearned) {
            if store.hasUnseenLearned { store.markLearnedSeen() }
        }
    }

    private var vocabularySection: some View {
        Section {
            HStack(spacing: 8) {
                TextField("Word", text: $newWord, prompt: Text("A name or term, like Supabase"))
                    .labelsHidden()
                    .onSubmit { addWord() }
                Button("Add") { addWord() }
                    .disabled(newWord.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            if !store.config.vocabulary.isEmpty {
                FlowLayout(spacing: 5) {
                    ForEach(store.config.vocabulary, id: \.self) { word in
                        WordChip(word: word) {
                            store.updateConfig { $0.vocabulary.removeAll { $0 == word } }
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("Vocabulary")
        } footer: {
            footnote("Words Yap should always listen for, on top of what it reads on screen.")
        }
    }

    private var replacementsSection: some View {
        Section {
            HStack(spacing: 8) {
                TextField("Heard", text: $newPhrase, prompt: Text("When Yap hears"))
                    .labelsHidden()
                Image(systemName: "arrow.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
                TextField("Replacement", text: $newReplacement, prompt: Text("Write this instead"))
                    .labelsHidden()
                    .onSubmit { addReplacement() }
                Button("Add") { addReplacement() }
                    .disabled(
                        newPhrase.trimmingCharacters(in: .whitespaces).isEmpty
                            || newReplacement.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            ForEach(store.config.replacements.sorted { $0.key.lowercased() < $1.key.lowercased() }, id: \.key) {
                phrase, replacement in
                HStack(spacing: 8) {
                    Text(phrase).foregroundStyle(.secondary)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                    Text(replacement)
                    Spacer()
                    RemoveButton(label: "Remove \(phrase)") {
                        store.updateConfig { $0.replacements.removeValue(forKey: phrase) }
                    }
                }
            }
        } header: {
            Text("Replacements")
        }
    }

    private var snippetsSection: some View {
        Section {
            HStack(spacing: 8) {
                TextField("Trigger", text: $newSnippetTrigger, prompt: Text("When you say"))
                    .labelsHidden()
                Image(systemName: "arrow.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
                TextField("Expansion", text: $newSnippetExpansion, prompt: Text("Yap writes"))
                    .labelsHidden()
                    .onSubmit { addSnippet() }
                Button("Add") { addSnippet() }
                    .disabled(
                        newSnippetTrigger.trimmingCharacters(in: .whitespaces).isEmpty
                            || newSnippetExpansion.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            ForEach(store.config.snippets.sorted { $0.key.lowercased() < $1.key.lowercased() }, id: \.key) {
                trigger, expansion in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(trigger).foregroundStyle(.secondary)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                    Text(expansion).lineLimit(2)
                    Spacer()
                    RemoveButton(label: "Remove \(trigger)") {
                        store.updateConfig { $0.snippets.removeValue(forKey: trigger) }
                    }
                }
            }
        } header: {
            Text("Snippets")
        } footer: {
            footnote("Say the trigger and Yap writes the longer text. Snippets sync with Yap on your iPhone.")
        }
    }

    private var updatesSection: some View {
        Section {
            Toggle(isOn: binding(\.checkForUpdates)) {
                Text("Check for updates automatically")
                Text("Notifies you when a new release is available.")
            }
            Toggle(isOn: binding(\.autoUpdate)) {
                Text("Install updates automatically")
                Text("Downloads and installs new releases in the background when you’re not dictating.")
            }
            .disabled(!store.config.checkForUpdates)

            UpdateStatusRow(store: store, version: appVersion)
        } header: {
            Text("Updates")
        } footer: {
            if case .waitingForIdle = store.updateStatus, store.config.autoUpdate {
                footnote("Yap restarts on its own once you’ve stepped away for a minute or two.")
            }
        }
    }

    private var appSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { store.loginItemEnabled },
                set: { store.setLoginItem($0) }
            )) {
                Text("Start Yap at login")
                if let note = store.loginItemNote {
                    Text(note).foregroundStyle(.red)
                }
            }

            LabeledContent("Files") {
                HStack(spacing: 6) {
                    Button("Config") {
                        if !FileManager.default.fileExists(atPath: Paths.config.path) {
                            store.config.save()
                        }
                        NSWorkspace.shared.open(Paths.config)
                    }
                    Button("Log") {
                        if FileManager.default.fileExists(atPath: Paths.log.path) {
                            NSWorkspace.shared.open(Paths.log)
                        }
                    }
                    Button("Data Folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([Paths.support])
                    }
                }
                .controlSize(.small)
            }

            LabeledContent("Yap \(appVersion)") {
                Button("Show the Walkthrough") { store.reopenOnboarding() }
                    .controlSize(.small)
            }
        } header: {
            Text("App")
        }
    }

    private func footnote(_ text: String, color: Color = .secondary) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
    }

    /// A toggle that also fetches its model the first time it is switched on.
    private func enhancementBinding(
        _ keyPath: WritableKeyPath<Config, Bool>, model: MeetingEnhancementModel
    ) -> Binding<Bool> {
        Binding(
            get: { store.config[keyPath: keyPath] },
            set: { value in
                store.updateConfig { $0[keyPath: keyPath] = value }
                if value { store.downloadEnhancementModel(model) }
            }
        )
    }

    /// Inline status for an optional meeting model: nothing once it is ready.
    @ViewBuilder
    private func enhancementModelRow(
        _ model: MeetingEnhancementModel, title: String, optional: Bool = false
    ) -> some View {
        let state = store.enhancementModelState(model)
        if !state.isReady {
            LabeledContent {
                switch state {
                case .downloading(let fraction):
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(fraction > 0.01 ? "Downloading \(Int((fraction * 100).rounded()))%" : "Downloading…")
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                case .failed:
                    Button("Try Again") { store.downloadEnhancementModel(model) }
                        .buttonStyle(MatteButtonStyle())
                default:
                    Button("Download") { store.downloadEnhancementModel(model) }
                        .buttonStyle(MatteButtonStyle())
                }
            } label: {
                Text(title)
                if case .failed(let message) = state {
                    Text("Download failed: \(message)")
                } else {
                    Text(optional
                        ? "\(model.displayName) runs on this Mac. Until it’s downloaded, WeSpeaker is used."
                        : "\(model.displayName) runs on this Mac. Until it’s downloaded, meetings finish without it.")
                }
            }
        }
    }

    private func binding(_ keyPath: WritableKeyPath<Config, Bool>) -> Binding<Bool> {
        Binding(
            get: { store.config[keyPath: keyPath] },
            set: { value in store.updateConfig { $0[keyPath: keyPath] = value } }
        )
    }

    private func pickAutoSendApp() {
        let panel = NSOpenPanel()
        panel.title = "Choose an App for Auto-Send"
        panel.prompt = "Add"
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK,
              let url = panel.url,
              let bundleID = Bundle(url: url)?.bundleIdentifier
        else { return }
        store.updateConfig { config in
            if !config.sendApps.contains(bundleID) { config.sendApps.append(bundleID) }
        }
    }

    private func addWord() {
        let trimmed = newWord.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        store.updateConfig { config in
            if !config.vocabulary.contains(trimmed) { config.vocabulary.append(trimmed) }
        }
        newWord = ""
    }

    private func addReplacement() {
        let phrase = newPhrase.trimmingCharacters(in: .whitespacesAndNewlines)
        let replacement = newReplacement.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !phrase.isEmpty, !replacement.isEmpty else { return }
        store.updateConfig { $0.replacements[phrase] = replacement }
        newPhrase = ""
        newReplacement = ""
    }

    private func addSnippet() {
        let trigger = newSnippetTrigger.trimmingCharacters(in: .whitespacesAndNewlines)
        let expansion = newSnippetExpansion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trigger.isEmpty, !expansion.isEmpty else { return }
        store.updateConfig { $0.snippets[trigger] = expansion }
        newSnippetTrigger = ""
        newSnippetExpansion = ""
    }
}

private struct SettingsSidebarRow: View {
    let category: AppStore.SettingsCategory
    let selected: Bool
    let badgeCount: Int?
    let showAttentionDot: Bool
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: category.symbol)
                    .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Palette.accent : .secondary)
                    .frame(width: 17, alignment: .center)

                Text(category.title)
                    .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? .primary : .secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                Spacer(minLength: 4)

                if showAttentionDot {
                    Circle()
                        .fill(Palette.accent)
                        .frame(width: 6, height: 6)
                } else if let badgeCount {
                    Text("\(badgeCount)")
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(selected ? Palette.accent : .secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(
                            Capsule().fill(
                                selected
                                    ? Palette.accent.opacity(scheme == .dark ? 0.22 : 0.14)
                                    : Color.primary.opacity(scheme == .dark ? 0.08 : 0.06)
                            )
                        )
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5.5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(
                        selected
                            ? Palette.accent.opacity(scheme == .dark ? 0.15 : 0.11)
                            : (hovering ? Color.primary.opacity(scheme == .dark ? 0.06 : 0.045) : .clear)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// The current version, what the updater is doing, and the one thing to do about it.
private struct UpdateStatusRow: View {
    @ObservedObject var store: AppStore
    let version: String

    var body: some View {
        let status = store.updateStatus
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("Yap \(version)")
                    Button("Changelog") { store.onShowChangelog?() }
                        .buttonStyle(.link)
                        .font(.system(size: 12))
                }
                HStack(spacing: 5) {
                    if case .checking = status {
                        ProgressView().controlSize(.mini)
                    } else if case .installing = status {
                        ProgressView().controlSize(.mini)
                    }
                    Text(store.updateHeadline)
                        .font(.system(size: 11))
                        .foregroundStyle(headlineColor(status))
                        .monospacedDigit()
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if case .downloading(_, let progress) = status {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .controlSize(.small)
                        .frame(maxWidth: 220)
                        .accessibilityLabel("Download progress")
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                if status.availableRelease != nil {
                    Button("Release Notes") { store.onOpenReleaseNotes?() }
                        .buttonStyle(MatteButtonStyle())
                }
                if let action = store.updatePrimaryAction {
                    Button(action.title) { store.perform(action) }
                        .buttonStyle(MatteButtonStyle(prominent: action != .check))
                        .disabled(status.isBusy || (action == .restart && store.isDictating))
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
    }

    private func headlineColor(_ status: UpdateStatus) -> Color {
        switch status {
        case .failed: return .red
        // Orange text this small is too faint on paper; the caret carries the colour instead.
        case .available, .waitingForIdle: return .primary
        default: return .secondary
        }
    }
}

struct ModelMeasuredStats: Equatable {
    let takeCount: Int
    let medianKeyUpMs: Double

    static func compute(from entries: [HistoryEntry]) -> [String: ModelMeasuredStats] {
        var buckets: [String: [Double]] = [:]
        for entry in entries {
            guard let model = entry.model, !model.isEmpty else { continue }
            guard let ms = entry.keyUpMs ?? entry.transcribeMs, ms.isFinite, ms >= 0 else { continue }
            buckets[model, default: []].append(ms)
        }
        var out: [String: ModelMeasuredStats] = [:]
        for (model, values) in buckets where !values.isEmpty {
            let sorted = values.sorted()
            let mid = sorted.count / 2
            let median = sorted.count.isMultiple(of: 2)
                ? (sorted[mid - 1] + sorted[mid]) / 2.0
                : sorted[mid]
            out[model] = ModelMeasuredStats(takeCount: values.count, medianKeyUpMs: median)
        }
        return out
    }
}

private struct ModelRow: View {
    let model: ModelID
    let cacheStamp: Int
    let showUnderlyingModelName: Bool
    let selected: Bool
    let ready: Bool
    let failed: Bool
    let phase: String
    let measured: ModelMeasuredStats?
    let onSelect: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    @State private var cached = false

    var body: some View {
        let profile = model.speedProfile
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                .font(.system(size: 14))
                .foregroundStyle(
                    selected
                        ? AnyShapeStyle(Palette.accent)
                        : (hovering && cached ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
                )
                .padding(.top, 2)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(profile.title)
                        .font(.system(size: 13, weight: .semibold))

                    if let badge = profile.badge {
                        Text(badge)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(selected ? Palette.accent : Color.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(
                                Capsule().fill(
                                    selected
                                        ? Palette.accent.opacity(scheme == .dark ? 0.2 : 0.14)
                                        : Surface.control(scheme)
                                )
                            )
                    }

                    if showUnderlyingModelName {
                        Text(model.displayName)
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }

                Text(profile.note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                // Speed & Accuracy bars + real numbers
                VStack(alignment: .leading, spacing: 3.5) {
                    metricBarRow(
                        label: "Speed",
                        score: profile.speedScore,
                        value: "\(profile.keyUpLatency) key-up",
                        tint: selected ? Palette.accent : Color.primary.opacity(0.65)
                    )
                    metricBarRow(
                        label: "Accuracy",
                        score: profile.accuracyScore,
                        value: profile.accuracySummary,
                        tint: selected ? Palette.accent.opacity(0.85) : Color.primary.opacity(0.55)
                    )
                }
                .padding(.top, 1)

                // Useful secondary numbers: WER, languages, disk footprint, live on-Mac median
                FlowLayout(spacing: 8) {
                    statChip(symbol: "chart.bar", text: profile.benchmarkTag)
                    statChip(symbol: "globe", text: profile.languageTag)
                    statChip(
                        symbol: cached ? "checkmark.circle" : "arrow.down.circle",
                        text: cached ? "\(profile.sizeTag) · Ready" : profile.sizeTag
                    )
                    if let measured {
                        statChip(
                            symbol: "gauge.with.dots.needle.67percent",
                            text: "Yours: \(Int(measured.medianKeyUpMs.rounded())) ms (\(measured.takeCount))"
                        )
                    }
                }
                .padding(.top, 1)
            }

            Spacer(minLength: 8)

            if selected {
                if failed {
                    Button("Try Again", action: onSelect).controlSize(.small)
                } else if !ready {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(phase.prefix(1).uppercased() + phase.dropFirst())
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            } else if !cached {
                Button("Download", action: onSelect).controlSize(.small)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .task(id: "\(cacheStamp)|\(ready)") {
            let model = model
            let value = await PageLoading.run { model.isCached }
            if !Task.isCancelled { cached = value }
        }
        .onTapGesture {
            if cached && !selected {
                onSelect()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : .isButton)
    }

    private func metricBarRow(label: String, score: Double, value: String, tint: Color) -> some View {
        HStack(spacing: 7) {
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 52, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(scheme == .dark ? 0.12 : 0.09))
                    Capsule().fill(tint)
                        .frame(width: max(4, geo.size.width * CGFloat(min(1, max(0, score)))))
                }
            }
            .frame(width: 58, height: 4.5)
            Text(value)
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .foregroundStyle(.primary.opacity(0.85))
                .lineLimit(1)
        }
    }

    private func statChip(symbol: String, text: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol)
                .font(.system(size: 9.5))
                .foregroundStyle(.tertiary)
            Text(text)
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

struct RemoveButton: View {
    let label: String
    var help = "Remove"
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "minus.circle.fill")
                .foregroundStyle(.tertiary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(label)
    }
}

/// One learned correction: what Yap heard, in secondary ink, and what the user meant, in primary ink.
private struct LearnedRow: View {
    let entry: LearnedEntry
    let onEdit: () -> Void
    let onAlways: () -> Void
    let onForget: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(entry.heard)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Image(systemName: "arrow.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
            Text(entry.intended)
                .lineLimit(1)
            if entry.kind.isContextual {
                Text("in context")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.5))
                    .help(contextHelp)
            }
            Spacer(minLength: 8)
            if entry.status == .pending {
                if entry.count < entry.sightingsNeeded {
                    Text("\(entry.count) of \(entry.sightingsNeeded)")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
                Button("Always", action: onAlways)
                    .controlSize(.small)
                    .help("Use this fix from now on")
            }
            Button("Edit…", action: onEdit)
                .buttonStyle(.link)
                .accessibilityLabel("Edit \(entry.heard) to \(entry.intended)")
            RemoveButton(label: "Forget \(entry.heard) → \(entry.intended)", help: "Forget", action: onForget)
        }
    }

    private var contextHelp: String {
        let words = entry.contextWords.prefix(6)
        guard !words.isEmpty else { return "Applies only when the words around it match." }
        return "Near: " + words.joined(separator: ", ")
    }
}

struct LearnedCorrectionEditor: View {
    let entry: LearnedEntry
    let save: (String, String) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var heard: String
    @State private var intended: String
    @State private var error: String?
    @FocusState private var editingReplacement: Bool

    init(entry: LearnedEntry, save: @escaping (String, String) throws -> Void) {
        self.entry = entry
        self.save = save
        _heard = State(initialValue: entry.heard)
        _intended = State(initialValue: entry.intended)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Edit learned correction").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Yap heard").foregroundStyle(.secondary)
                    TextField("Yap heard", text: $heard).labelsHidden()
                }
                GridRow {
                    Text("Type instead").foregroundStyle(.secondary)
                    TextField("Type instead", text: $intended).labelsHidden()
                        .focused($editingReplacement)
                }
            }
            .textFieldStyle(.roundedBorder)
            if let error {
                Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            } else if entry.kind.isContextual {
                Text("This correction will still apply only in context.")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    do {
                        try save(heard, intended)
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(heard == entry.heard && intended == entry.intended)
            }
        }
        .padding(22)
        .frame(width: 410)
        .onAppear { editingReplacement = true }
        .onChange(of: heard) { error = nil }
        .onChange(of: intended) { error = nil }
    }
}

private struct WordChip: View {
    let word: String
    let onRemove: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 4) {
            Text(word).font(.system(size: 12))
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 14, height: 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(word)")
        }
        .padding(.leading, 8)
        .padding(.trailing, 3)
        .frame(height: 22)
        .background(Surface.wash(scheme), in: Capsule())
        .overlay(Capsule().strokeBorder(Surface.faintHairline(scheme), lineWidth: 0.5))
    }
}

/// Lays chips out left to right, wrapping onto new lines.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: proposal.width ?? rows.width, height: rows.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(subviews, width: bounds.width)
        for (subview, origin) in zip(subviews, rows.origins) {
            let size = subview.sizeThatFits(.unspecified)
            let clampedWidth = bounds.width.isFinite ? min(size.width, bounds.width) : size.width
            subview.place(
                at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
                proposal: ProposedViewSize(width: clampedWidth, height: size.height)
            )
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (origins: [CGPoint], width: CGFloat, height: CGFloat) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (origins, widest, y + rowHeight)
    }
}

private struct AutoSendAppRow: View {
    let bundleID: String
    let remove: () -> Void
    private struct AppInfo: @unchecked Sendable {
        let name: String
        let icon: NSImage
    }
    @State private var app: AppInfo?

    var body: some View {
        let name = app?.name ?? bundleID
        HStack(spacing: 8) {
            (app.map { Image(nsImage: $0.icon) } ?? Image(systemName: "app"))
                .resizable()
                .frame(width: 18, height: 18)
                .accessibilityHidden(true)
            Text(name)
            Spacer()
            RemoveButton(label: "Remove \(name)", action: remove)
        }
        .task(id: bundleID) {
            let id = bundleID
            let result = await PageLoading.run { () -> AppInfo? in
                guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
                return AppInfo(name: FileManager.default.displayName(atPath: url.path),
                               icon: NSWorkspace.shared.icon(forFile: url.path))
            }
            if !Task.isCancelled { app = result }
        }
    }
}

// MARK: - Hotkey recorder

/// Every dictation key on one line, like a shortcut field: click a key to change it, hover it
/// for × (or right-click it) to remove it or switch 1×/2×/3× tap count, and + to add another.
private struct HotkeyKeysField: View {
    /// Display names, the main key first.
    let keys: [String]
    /// Canonical raw spec strings matching `keys`, used to toggle 1× / 2× / 3× via context menu.
    var rawSpecs: [String] = []
    let canAdd: Bool
    var allowEmpty: Bool = false
    var emptyAddLabel: String? = nil
    let onSuspend: (Bool) -> Void
    /// A recorded hotkey for slot `index`, or a new one when `index` is nil.
    let onRecorded: (String, Int?) -> Void
    let onRemove: (Int) -> Void

    @State private var target: Int??
    @State private var monitor: Any?
    @State private var pendingModifiers: [String] = []
    @State private var capturedBaseSpec: String?
    @State private var capturedTapCount: Int = 0
    @State private var commitWork: DispatchWorkItem?
    @Environment(\.controlActiveState) private var activeState

    private var isRecording: Bool { target != nil }

    private var recordingPrompt: String {
        if let base = capturedBaseSpec {
            let display = (try? HotkeySpec.parse(base))?.displayName ?? base
            if capturedTapCount == 1 {
                return "\(display) — tap again for 2×"
            } else {
                return "2× \(display) — tap again for 3×"
            }
        }
        return "Press key or click (tap twice for 2×)"
    }

    var body: some View {
        HStack(spacing: 0) {
            if target != nil {
                Text(recordingPrompt)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Palette.accent)
                    .lineLimit(1)
                    .padding(.trailing, 8)
                Button("Cancel") { stopRecording() }
                    .controlSize(.small)
            } else {
                ForEach(Array(keys.enumerated()), id: \.offset) { index, label in
                    let raw = index < rawSpecs.count ? rawSpecs[index] : nil
                    let parsed = raw.flatMap { try? HotkeySpec.parse($0) }
                    HotkeyToken(
                        label: label,
                        tapCount: parsed?.tapCount ?? 1,
                        removable: allowEmpty || keys.count > 1,
                        onChange: { startRecording(index) },
                        onSetTapCount: parsed.map { spec in
                            { count in onRecorded(spec.withTapCount(count), index) }
                        },
                        onRemove: { onRemove(index) }
                    )
                }
                if canAdd {
                    Button {
                        startRecording(nil)
                    } label: {
                        if keys.isEmpty, let emptyAddLabel {
                            Text(emptyAddLabel)
                                .font(.system(size: 11.5, weight: .medium))
                        } else {
                            Image(systemName: "plus")
                                .font(.system(size: 10, weight: .semibold))
                        }
                    }
                    .buttonStyle(ChipButtonStyle(selected: false))
                    .padding(.leading, keys.isEmpty ? 0 : 3)
                    .help(keys.isEmpty ? "Record a keyboard shortcut, double-tap, or mouse button" : "Add another key, double-tap, or middle/side mouse button")
                    .accessibilityLabel(keys.isEmpty ? "Set shortcut" : "Add another dictation key")
                }
            }
        }
        .onDisappear { stopRecording() }
        // Leaving the window mid-recording must never leave the hotkey switched off.
        .onChange(of: activeState) { _, state in
            if state != .key { stopRecording() }
        }
    }

    private func recordCandidate(_ baseSpec: String) {
        commitWork?.cancel()
        commitWork = nil

        if let existing = capturedBaseSpec, HotkeySpec.same(existing, baseSpec) {
            capturedTapCount += 1
            if capturedTapCount >= 3 {
                finish("triple:\(baseSpec)")
                return
            }
            let work = DispatchWorkItem {
                guard self.isRecording, let base = self.capturedBaseSpec else { return }
                let spec = self.capturedTapCount == 2 ? "double:\(base)" : base
                self.finish(spec)
            }
            commitWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.32, execute: work)
        } else {
            capturedBaseSpec = baseSpec
            capturedTapCount = 1
            let work = DispatchWorkItem {
                guard self.isRecording, let base = self.capturedBaseSpec else { return }
                let spec = self.capturedTapCount == 2 ? "double:\(base)" : base
                self.finish(spec)
            }
            commitWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.38, execute: work)
        }
    }

    private func finish(_ spec: String) {
        let slot = target ?? nil
        stopRecording()
        onRecorded(spec, slot)
    }

    /// Records into slot `index`, or a new key when it is nil.
    private func startRecording(_ index: Int?) {
        guard !isRecording else { return }
        target = .some(index)
        pendingModifiers = []
        capturedBaseSpec = nil
        capturedTapCount = 0
        commitWork?.cancel()
        commitWork = nil
        onSuspend(true)

        // Function keys (f1..f20) automatically set `.function` on macOS, so only include `fn`
        // in chords when the non-modifier key is not itself a function key.
        func isFunctionKeyToken(_ token: String) -> Bool {
            token.hasPrefix("f") && Int(token.dropFirst()) != nil
        }

        // The modifiers held with a key or mouse button, in the order the parser spells them.
        func combo(_ flags: NSEvent.ModifierFlags, _ token: String, includeFn: Bool = true) -> String {
            var parts: [String] = []
            if includeFn && flags.contains(.function) { parts.append("fn") }
            if flags.contains(.control) { parts.append("ctrl") }
            if flags.contains(.option) { parts.append("opt") }
            if flags.contains(.command) { parts.append("cmd") }
            if flags.contains(.shift) { parts.append("shift") }
            parts.append(token)
            return parts.joined(separator: "+")
        }

        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged, .otherMouseDown]) { event in
            if event.type == .keyDown {
                if event.isARepeat { return nil }
                let mods = event.modifierFlags.intersection([.control, .option, .command, .shift, .function])
                if event.keyCode == 53 && mods.intersection([.control, .option, .command, .shift]).isEmpty {
                    stopRecording()
                    return nil
                }
                guard let keyToken = HotkeySpec.keyToken(for: event.keyCode) else { return nil }
                let fnKey = isFunctionKeyToken(keyToken)
                let effectiveMods = fnKey ? mods.subtracting(.function) : mods
                // Never allow binding a bare non-function letter/digit/space globally without a modifier.
                if effectiveMods.isEmpty && !fnKey { return nil }
                pendingModifiers = []
                recordCandidate(combo(event.modifierFlags, keyToken, includeFn: !fnKey))
                return nil
            }

            // Only the middle and side buttons; left and right clicks keep working (Cancel).
            if event.type == .otherMouseDown {
                guard let mouseToken = HotkeySpec.mouseToken(for: event.buttonNumber) else { return nil }
                pendingModifiers = []
                recordCandidate(combo(event.modifierFlags, mouseToken, includeFn: true))
                return nil
            }

            if event.type == .flagsChanged {
                let flags = event.modifierFlags.intersection([.control, .option, .command, .shift, .function])
                if !flags.isEmpty {
                    if let token = HotkeySpec.modifierToken(for: event.keyCode),
                        !pendingModifiers.contains(token)
                    {
                        pendingModifiers.append(token)
                    }
                } else if !pendingModifiers.isEmpty {
                    let recorded = pendingModifiers.joined(separator: "+")
                    pendingModifiers = []
                    recordCandidate(recorded)
                }
                return nil
            }
            return event
        }
    }

    private func stopRecording() {
        guard isRecording else { return }
        target = nil
        pendingModifiers = []
        capturedBaseSpec = nil
        capturedTapCount = 0
        commitWork?.cancel()
        commitWork = nil
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        onSuspend(false)
    }
}

/// One shortcut key in the field: a keycap that records a replacement when clicked, with a
/// remove badge on hover and a right-click menu to toggle Single / Double (2×) / Triple (3×).
private struct HotkeyToken: View {
    let label: String
    var tapCount: Int = 1
    let removable: Bool
    let onChange: () -> Void
    var onSetTapCount: ((Int) -> Void)? = nil
    let onRemove: () -> Void

    @State private var hovering = false
    /// The badge pokes out past the keycap, so it keeps itself shown while the pointer is on it.
    @State private var hoveringBadge = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: onChange) {
            Keycap(label: label)
                .overlay(
                    RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                        .strokeBorder(Palette.accent.opacity(hovering ? 0.6 : 0), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .help("Click to change · Right-click for 2× / 3× tap")
        .accessibilityLabel("\(label), shortcut key")
        .accessibilityHint("Records a new key in its place")
        .padding(.horizontal, 3)
        .overlay(alignment: .topTrailing) {
            if removable && (hovering || hoveringBadge) {
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.primary.opacity(scheme == .dark ? 0.7 : 0.55))
                        .background(Circle().fill(Color(nsColor: .windowBackgroundColor)).padding(1))
                }
                .buttonStyle(.plain)
                .offset(x: 2, y: -6)
                .onHover { hoveringBadge = $0 }
                .help("Remove this key")
                .accessibilityLabel("Remove \(label)")
                .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering || hoveringBadge)
        .contextMenu {
            Button("Change…", action: onChange)
            if let onSetTapCount {
                Divider()
                Button(tapCount == 1 ? "✓ Single press" : "Single press") { onSetTapCount(1) }
                Button(tapCount == 2 ? "✓ Double-tap / click (2×)" : "Double-tap / click (2×)") { onSetTapCount(2) }
                Button(tapCount == 3 ? "✓ Triple-tap / click (3×)" : "Triple-tap / click (3×)") { onSetTapCount(3) }
            }
            if removable {
                Divider()
                Button("Remove", action: onRemove)
            }
        }
    }
}

/// Settings controls for Secure Enclave + Touch ID encryption of Ambient moments.
private struct AmbientVaultSettingsRow: View {
    @ObservedObject var store: AppStore
    @State private var busy = false
    @State private var statusMessage: String?

    private var encryptedCount: Int {
        store.meetingSessions.filter { $0.isAmbient && $0.isEncrypted }.count
    }

    private var plaintextCount: Int {
        store.meetingSessions.filter {
            $0.isAmbient && !$0.isEncrypted && $0.status != .recording && $0.status != .finalizing
        }.count
    }

    var body: some View {
        let available = AmbientVault.isHardwareAvailable
        VStack(alignment: .leading, spacing: 6) {
            Toggle(
                isOn: Binding(
                    get: { store.config.ambientEncryptWithSecureEnclave },
                    set: { enabled in
                        statusMessage = nil
                        if enabled {
                            // Provision the Secure Enclave keypair immediately (public key only, no prompt).
                            do {
                                _ = try SecureEnclaveVaultBackend.shared.ensurePublicKey()
                                store.updateConfig { $0.ambientEncryptWithSecureEnclave = true }
                            } catch {
                                statusMessage = error.localizedDescription
                            }
                        } else {
                            store.updateConfig { $0.ambientEncryptWithSecureEnclave = false }
                        }
                    }
                )
            ) {
                Text("Encrypt Ambient moments with Touch ID")
                Text(available
                    ? "Locks Ambient transcripts, notes, and audio using this Mac’s Secure Enclave chip. Each moment requires Touch ID to decrypt for that single view."
                    : "Requires a Mac with a Secure Enclave (Apple Silicon or T2).")
            }
            .disabled(!available || busy)

            if available, store.config.ambientEncryptWithSecureEnclave || encryptedCount > 0 {
                HStack(spacing: 10) {
                    Image(systemName: encryptedCount > 0 ? "lock.shield.fill" : "lock.shield")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text("\(encryptedCount) locked · \(plaintextCount) unencrypted")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 6)
                    if busy {
                        ProgressView().controlSize(.small)
                    } else {
                        if plaintextCount > 0 {
                            Button("Lock existing (\(plaintextCount))") {
                                encryptExisting()
                            }
                            .controlSize(.small)
                            .help("Encrypt all existing unencrypted Ambient moments using the Secure Enclave public key")
                        }
                        if encryptedCount > 0 {
                            Button("Decrypt all (\(encryptedCount))") {
                                decryptExisting()
                            }
                            .controlSize(.small)
                            .help("Requires Touch ID to permanently decrypt locked Ambient moments back to plaintext")
                        }
                    }
                }
                .padding(.leading, 2)
            }

            if let statusMessage {
                Text(statusMessage)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 2)
            }
        }
    }

    private func encryptExisting() {
        busy = true
        statusMessage = nil
        Task.detached(priority: .userInitiated) {
            do {
                let count = try AmbientVault.encryptAllPlaintextAmbientSessions()
                await MainActor.run {
                    busy = false
                    statusMessage = count == 0
                        ? "All Ambient moments are already locked."
                        : "Locked \(count) Ambient moment\(count == 1 ? "" : "s") with Secure Enclave."
                    store.meetingsRevision &+= 1
                    store.reloadMeetings()
                }
            } catch {
                let msg = error.localizedDescription
                await MainActor.run {
                    busy = false
                    statusMessage = msg
                }
            }
        }
    }

    private func decryptExisting() {
        busy = true
        statusMessage = nil
        Task.detached(priority: .userInitiated) {
            do {
                let count = try AmbientVault.decryptAllEncryptedAmbientSessions()
                await MainActor.run {
                    busy = false
                    statusMessage = count == 0
                        ? nil
                        : "Decrypted \(count) Ambient moment\(count == 1 ? "" : "s")."
                    store.meetingsRevision &+= 1
                    store.reloadMeetings()
                }
            } catch let err as AmbientVaultError where err == .authenticationCanceled {
                await MainActor.run {
                    busy = false
                    statusMessage = nil
                }
            } catch {
                let msg = error.localizedDescription
                await MainActor.run {
                    busy = false
                    statusMessage = msg
                }
            }
        }
    }
}

@MainActor
private final class NarrationMusicModelState: ObservableObject {
    @Published var isCached: Bool = false
    @Published var bytesOnDisk: Int64? = nil
    @Published var downloadProgress: Double? = nil
    @Published var errorMessage: String? = nil

    func refresh() {
        Task.detached(priority: .utility) {
            let cached = NarrationMusicClient.isModelCached()
            let bytes = NarrationMusicClient.cachedModelBytes()
            let downloading = await NarrationMusicClient.shared.isDownloading()
            await MainActor.run {
                self.isCached = cached
                self.bytesOnDisk = bytes
                if !downloading && self.downloadProgress != nil && cached {
                    self.downloadProgress = nil
                }
            }
        }
    }

    func download() {
        guard downloadProgress == nil else { return }
        downloadProgress = 0
        errorMessage = nil
        Task { [weak self] in
            let stateRef = self
            let ok = await NarrationMusicClient.shared.downloadModel { fraction in
                Task { @MainActor in
                    guard let stateRef, let current = stateRef.downloadProgress else { return }
                    stateRef.downloadProgress = max(current, fraction)
                }
            }
            guard let self else { return }
            self.downloadProgress = nil
            if !ok {
                self.errorMessage = !NarrationMusicClient.isBinaryAvailable()
                    ? "The MLX helper isn't in this build."
                    : "Download didn't finish. Try again."
            }
            self.refresh()
            NotificationCenter.default.post(name: ModelStorageManager.storageDidChangeNotification, object: nil)
        }
    }

    func delete() {
        errorMessage = nil
        Task { [weak self] in
            do {
                try await NarrationMusicClient.shared.deleteModel()
            } catch {
                await MainActor.run {
                    self?.errorMessage = "Couldn't delete: \(error.localizedDescription)"
                }
            }
            self?.refresh()
            NotificationCenter.default.post(name: ModelStorageManager.storageDidChangeNotification, object: nil)
        }
    }
}

private struct NarrationMusicModelRow: View {
    @StateObject private var state = NarrationMusicModelState()

    private var formattedSize: String {
        guard let bytes = state.bytesOnDisk else {
            return NarrationMusicClient.approximateModelSizeLabel
        }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    var body: some View {
        LabeledContent {
            trailingControl
        } label: {
            Text("Music generator model")
            if let error = state.errorMessage {
                Text(error)
                    .foregroundStyle(.red)
            } else if state.downloadProgress != nil {
                Text("Downloading Stable Audio 3 Small (\(NarrationMusicClient.approximateModelSizeLabel))…")
            } else if state.isCached {
                Text("Cached · \(formattedSize) · On-device MLX, zero idle memory.")
            } else {
                Text("Requires one-time \(NarrationMusicClient.approximateModelSizeLabel) download for on-device underscore generation.")
            }
        }
        .onAppear { state.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: ModelStorageManager.storageDidChangeNotification)) { _ in
            state.refresh()
        }
    }

    @ViewBuilder
    private var trailingControl: some View {
        if let progress = state.downloadProgress {
            HStack(spacing: 6) {
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .tint(Palette.accent)
                    .frame(width: 68)
                Text("\(Int((progress * 100).rounded()))%")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 32, alignment: .trailing)
            }
        } else if state.isCached {
            Button("Delete") {
                state.delete()
            }
            .buttonStyle(MatteButtonStyle())
            .help("Remove the downloaded music model. You can download it again anytime.")
        } else {
            Button("Download (\(NarrationMusicClient.approximateModelSizeLabel))") {
                state.download()
            }
            .buttonStyle(MatteButtonStyle())
        }
    }
}


private struct BriefReminderSettings: View {
    @ObservedObject var store: AppStore
    @State private var requesting = false

    private func setting(_ key: WritableKeyPath<Config, Bool>) -> Binding<Bool> {
        Binding(get: { store.config[keyPath: key] }, set: { enabled in
            store.briefReminderError = nil
            guard enabled else {
                store.updateConfig { $0[keyPath: key] = false }
                return
            }
            requesting = true
            Task { @MainActor in
                defer { requesting = false }
                do {
                    try await MeetingReminderSync.requestAccess()
                    store.updateConfig { $0[keyPath: key] = true }
                } catch {
                    store.briefReminderError = error.localizedDescription
                }
            }
        })
    }

    var body: some View {
        Group {
            Toggle(isOn: setting(\.meetingAutoReminders)) {
                Text("Automatically add my action items to Reminders")
                Text("Only open tasks assigned to your name in new meeting briefs go to your default list. The model can misidentify owners. Your account may sync this list across devices.")
            }
            .disabled(!store.config.meetingBrief && !store.config.meetingAutoReminders)
            Toggle(isOn: setting(\.meetingReminderSync)) {
                Text("Sync completion with Apple Reminders")
                Text("Complete or reopen a task in either app. Only reminders added by Yap are linked. Edits and deletions stay separate.")
            }
            if let error = store.briefReminderError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
        .disabled(requesting)
    }
}
