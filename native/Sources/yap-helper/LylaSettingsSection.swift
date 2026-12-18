import FluidAudio
import SwiftUI

struct LylaSettingsSection: View {
    @ObservedObject var store: AppStore
    @State private var showCommands = false

    private var guidance: String {
        if !store.config.ambientEnabled { return "Turn on Ambient recording below to use voice commands." }
        if !store.state.accessibility { return "Allow Yap in System Settings → Privacy & Security → Accessibility." }
        if !store.state.modelReady { return "Waiting for the local dictation model." }
        if !store.ambientSnapshot.isActivelyListening || !store.ambientSnapshot.activeMutedPeers.isEmpty {
            return "Voice commands are paused until Ambient can listen again."
        }
        return "Focus an empty text field and say “Hey Lyla, dictate I’ll arrive in ten minutes.”"
    }

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { store.config.lylaEnabled }, set: { enabled in
                store.updateConfig { $0.lylaEnabled = enabled }
            })) {
                Text("Listen for voice commands")
                Text(store.config.lylaEnabled ? guidance : "Say a custom phrase directly, or use “Hey Lyla” to dictate or read aloud. Requires Ambient recording and Accessibility.")
            }
            LabeledContent {
                Button("Manage Commands…") { showCommands = true }
                    .sheet(isPresented: $showCommands) { LylaCommandSheet(store: store) }
            } label: {
                Text("Custom commands")
                let pending = store.lylaCommands.pendingHooks.count
                Text(pending > 0 ? "\(pending) awaiting approval" : "Say a whole phrase like “open Calendar”. No wake words needed.")
            }
            if store.config.lylaEnabled {
                if #available(macOS 15, *) {
                    LylaReadingRow(screenContext: store.config.screenContext,
                                   caramel: store.config.ttsEngine == TTSEngineID.caramel.rawValue) {
                        store.focusSettingsAnchor = "tts"
                    }
                    if !store.config.screenContext {
                        Text("To read the focused window, enable “Use what’s on screen” in Dictation.")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("Reading aloud requires macOS 15 or later.").foregroundStyle(.secondary)
                }
                Toggle(isOn: Binding(get: { store.config.lylaAllowSend }, set: { enabled in
                    store.updateConfig { $0.lylaAllowSend = enabled }
                })) {
                    Text("Allow voice-confirmed sending")
                    Text("In supported apps, say “Hey Lyla, send message” within 30 seconds of dictating. Check the recipient, then say “Hey Lyla, confirm send” within 8 seconds. “Hey Lyla, cancel” leaves the draft in place.")
                }
                Toggle(isOn: Binding(get: { store.config.lylaComputerControlEnabled }, set: { enabled in
                    store.updateConfig { $0.lylaComputerControlEnabled = enabled }
                })) {
                    Text("Computer Control (Beta)")
                    Text("Zero-LLM local actions: scroll, undo/copy/paste, window tiling, Shortcuts, Raycast deeplinks, and AX button clicks. Blocks password fields and gates risky actions. Press Esc Esc or say “stop” anytime.")
                }
                if store.config.lylaComputerControlEnabled {
                    Picker("Delegation mode", selection: Binding(get: { store.config.lylaComputerControlMode }, set: { mode in
                        store.updateConfig { $0.lylaComputerControlMode = mode }
                    })) {
                        ForEach([LylaControlMode.assist, .review, .background, .drive, .guide, .dryRun]) { mode in
                            Text("\(mode.displayName) — \(mode.shortDescription)").tag(mode)
                        }
                    }
                }
            }
        } header: {
            Text("LYLA assistant · Beta")
        } footer: {
            Text("Commands run on this Mac. Ambient can save commands and drafts with the recording. Other voices or recordings can trigger LYLA.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

@available(macOS 15, *)
private struct LylaReadingRow: View {
    let screenContext: Bool
    let caramel: Bool
    let chooseVoice: () -> Void
    @ObservedObject private var installer = CaramelInstaller.shared
    private var usesCaramel: Bool { caramel && installer.ready }
    @State private var downloading = false
    @State private var ready: Bool?
    @State private var failed = false

    var body: some View {
        LabeledContent {
            Button("Choose voice…", action: chooseVoice)
            if downloading {
                ProgressView().controlSize(.small)
            } else if !usesCaramel && ready == false {
                Button(failed ? "Retry download" : "Download voice (193 MB)") {
                    downloading = true
                    Task {
                        do {
                            _ = try await PocketTtsSmallDownloader.ensurePack(.phonon31m)
                            ready = true
                            ModelStorageManager.shared.refresh()
                        } catch { failed = true }
                        downloading = false
                    }
                }
            }
        } label: {
            Text(usesCaramel ? "Read aloud with Caramel-2" : "Read aloud with Phonon")
            if caramel && !usesCaramel {
                Text("Finish installing Caramel-2 in Read Aloud Voice. LYLA can use an installed Phonon voice in the meantime.")
            } else if ready == false && !usesCaramel {
                Text("Install Phonon or choose Caramel-2 for narration commands.")
            } else {
                Text(screenContext
                     ? "Use a custom phrase or say “Hey Lyla, what’s going on?” to hear the focused window. Say “Hey Lyla, stop” to interrupt."
                     : "Use a custom phrase to read saved text aloud. Say “Hey Lyla, stop” to interrupt.")
            }
        }
        .task {
            ready = await Task.detached(priority: .utility) {
                ModelStorageInspector.isComponentInstalled(.phononTTS, roots: .live, llmChoice: .auto)
            }.value
        }
    }
}
