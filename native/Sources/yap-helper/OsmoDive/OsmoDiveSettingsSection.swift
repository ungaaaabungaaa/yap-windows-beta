import AppKit
import DiveCore
import SwiftUI

/// Settings → Pilot: clean, proxy-first voice Mac control matching Yap's native form style.
struct OsmoDiveSettingsSection: View {
    @ObservedObject var engine: OsmoEngine
    @Environment(\.colorScheme) private var scheme

    private var statusInfo: (label: String, active: Bool, warning: Bool) {
        if !engine.config.enabled {
            return ("Off", false, false)
        }
        if !engine.accessibilityGranted {
            return ("Needs Accessibility", false, true)
        }
        if engine.isListening {
            return ("Listening", true, false)
        }
        if engine.isWorking {
            return ("Working", true, false)
        }
        return ("Ready", true, false)
    }

    private var chatModels: [String] {
        engine.availableModels.filter { id in
            let lower = id.lowercased()
            return !lower.contains("image")
                && !lower.contains("video")
                && !lower.contains("embed")
                && !lower.contains("tts")
                && !lower.contains("whisper")
                && !lower.hasPrefix("tab_")
        }
    }

    var body: some View {
        pilotSection
        proxySection
        controlsSection
        permissionsSection
    }

    // MARK: - 1. Pilot

    private var pilotSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { engine.config.enabled },
                set: { engine.setEnabled($0) }
            )) {
                Text("Enable Pilot")
                Text("Control your Mac by voice using Accessibility and AI.")
            }

            LabeledContent {
                statusPill
            } label: {
                Text("Status")
                if engine.config.enabled {
                    Text(engine.activeModelLabel)
                }
            }

            LabeledContent("Shortcut") {
                HStack(spacing: 6) {
                    Text("Hold")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    OsmoKeycap(label: "Right ⌥")
                    Text("to talk")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Pilot")
        }
        .onAppear {
            engine.refreshPermissions()
        }
    }

    private var statusPill: some View {
        let info = statusInfo
        return HStack(spacing: 5) {
            Circle()
                .fill(info.active ? Palette.accent : (info.warning ? Palette.accent : Color.secondary.opacity(0.45)))
                .frame(width: 6, height: 6)
            Text(info.label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(info.active ? Palette.ink(scheme) : .secondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            Capsule().fill(
                info.active
                    ? Palette.accent.opacity(scheme == .dark ? 0.16 : 0.11)
                    : Surface.stage(scheme)
            )
        )
        .overlay(
            Capsule().strokeBorder(
                info.active ? Palette.accent.opacity(0.35) : Surface.hairline(scheme),
                lineWidth: 0.5
            )
        )
    }

    // MARK: - 2. Proxy & Model

    private var proxySection: some View {
        Section {
            LabeledContent {
                Button(engine.isFetchingModels ? "Connecting…" : "Reconnect") {
                    engine.autoConnectProxy(force: true)
                }
                .buttonStyle(MatteButtonStyle(prominent: false))
                .disabled(engine.isFetchingModels)
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(engine.detectedProxyLabel != nil ? Color.green : Palette.accent)
                        .frame(width: 7, height: 7)
                    Text(engine.detectedProxyLabel.map { "Connected to \($0)" } ?? "Proxy not detected")
                }
                if let status = engine.connectionStatus, !status.isEmpty {
                    Text(status)
                } else {
                    Text("Uses your configured proxy automatically. Local model support coming soon.")
                }
            }

            LabeledContent {
                HStack(spacing: 6) {
                    if !chatModels.isEmpty {
                        Menu {
                            ForEach(chatModels, id: \.self) { modelID in
                                Button {
                                    var cfg = engine.config
                                    cfg.model = modelID
                                    engine.applyConfig(cfg)
                                } label: {
                                    if engine.config.model == modelID {
                                        Label(modelID, systemImage: "checkmark")
                                    } else {
                                        Text(modelID)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Text(engine.activeModelLabel)
                                    .font(.system(size: 12, weight: .medium))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 9)
                            .frame(height: 26)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Surface.control(scheme, hovering: false))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(Surface.hairline(scheme), lineWidth: 0.5)
                            )
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    } else {
                        Text(engine.activeModelLabel)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }
            } label: {
                Text("Agent model")
                if !engine.config.strongModel.isEmpty && engine.config.strongModel != engine.config.model {
                    Text("Escalates complex steps to \(engine.config.strongModel)")
                } else {
                    Text("Fast planner for screen actions")
                }
            }
        } header: {
            Text("Proxy")
        }
    }

    // MARK: - 3. Controls & Safety

    private var controlsSection: some View {
        Section {
            Toggle(isOn: configBinding(\.hotkeyEnabled)) {
                Text("Right Option hotkey")
                Text("Hold Right ⌥ anywhere to speak a command to Pilot.")
            }

            Toggle(isOn: configBinding(\.askBeforeRisky)) {
                Text("Ask before risky steps")
                Text("Confirm before sending messages, deleting files, or paying.")
            }

            Toggle(isOn: configBinding(\.lookAtPictures)) {
                Text("Look at pictures")
                Text("Captures a screenshot only when Accessibility labels aren't enough. Never saved to disk.")
            }
        } header: {
            Text("Controls & Safety")
        }
    }

    // MARK: - 4. Permissions

    private var permissionsSection: some View {
        Section {
            permissionRow(
                title: "Accessibility",
                detail: "Reads controls on screen and performs clicks and typing.",
                granted: engine.accessibilityGranted,
                optional: false,
                actionTitle: engine.accessibilityGranted ? "Open Settings" : "Allow…",
                action: { engine.requestAccessibility() }
            )

            permissionRow(
                title: "Microphone",
                detail: "Listens when you hold Right Option to speak a command.",
                granted: engine.microphoneGranted,
                optional: false,
                actionTitle: engine.microphoneGranted ? "Open Settings" : "Allow…",
                action: { engine.requestMicrophone() }
            )

            permissionRow(
                title: "Screen Recording",
                detail: engine.screenRecordingGranted
                    ? "Allowed — Look at pictures is ready."
                    : "Optional — enables Look at pictures. macOS may ask to reopen Yap after allowing.",
                granted: engine.screenRecordingGranted,
                optional: true,
                actionTitle: engine.screenRecordingGranted ? "Open Settings" : "Allow…",
                action: { engine.requestScreenRecording() }
            )
        } header: {
            HStack {
                Text("Permissions")
                Spacer()
                Button {
                    engine.refreshPermissions()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10.5, weight: .medium))
                        Text("Refresh")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(QuietButtonStyle())
            }
        }
    }

    private func permissionRow(
        title: String,
        detail: String,
        granted: Bool,
        optional: Bool,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        LabeledContent {
            HStack(spacing: 8) {
                permissionBadge(granted: granted, optional: optional)
                Button(actionTitle, action: action)
                    .buttonStyle(MatteButtonStyle(prominent: !granted && !optional))
            }
        } label: {
            Text(title)
            Text(detail)
        }
    }

    private func permissionBadge(granted: Bool, optional: Bool) -> some View {
        let label = granted ? "Allowed" : (optional ? "Optional" : "Required")
        let dotColor: Color = granted ? .green : (optional ? .secondary.opacity(0.5) : Palette.accent)
        return HStack(spacing: 5) {
            Circle()
                .fill(dotColor)
                .frame(width: 6, height: 6)
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(granted ? .secondary : (optional ? .secondary : Palette.ink(scheme)))
        }
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Surface.stage(scheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Surface.hairline(scheme), lineWidth: 0.5)
        )
    }

    // MARK: - Helpers

    private func configBinding<Value>(_ keyPath: WritableKeyPath<OsmoDiveConfig, Value>) -> Binding<Value> {
        Binding(
            get: { engine.config[keyPath: keyPath] },
            set: { newValue in
                var cfg = engine.config
                cfg[keyPath: keyPath] = newValue
                engine.applyConfig(cfg)
            }
        )
    }
}

/// A keyboard keycap matching Yap's Settings keycap style.
private struct OsmoKeycap: View {
    let label: String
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
            .shadow(color: .black.opacity(scheme == .dark ? 0.45 : 0.2), radius: 0, y: 1)
    }
}
