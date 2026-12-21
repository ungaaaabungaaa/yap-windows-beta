import SwiftUI

/// Compact Pilot control card for Yap's Home right rail (or wider hero placement).
/// Matches `HomeRecordComposerCard` and `HomeCompactAmbientBar` styling verbatim.
struct HomePilotCard: View {
    @ObservedObject var engine: OsmoEngine
    var onOpenSettings: () -> Void
    var compact: Bool = true

    @Environment(\.colorScheme) private var scheme
    @State private var commandDraft: String = ""

    private var statusText: String {
        if !engine.config.enabled { return "Off" }
        if !engine.accessibilityGranted { return "Needs Access" }
        if engine.isListening { return "Listening" }
        if engine.isWorking { return "Working" }
        return "Ready"
    }

    private var isActive: Bool {
        engine.config.enabled && engine.accessibilityGranted
    }

    private var hasWarning: Bool {
        engine.config.enabled && !engine.accessibilityGranted
    }

    private var canRun: Bool {
        !commandDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && engine.hud.question == nil
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        VStack(spacing: 0) {
            // Header row
            HStack(spacing: 6) {
                Circle()
                    .fill(isActive || hasWarning ? Palette.accent : Color.secondary.opacity(0.45))
                    .frame(width: 6, height: 6)

                Text("Pilot")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(statusText)
                    .font(.system(size: 11))
                    .foregroundStyle(hasWarning ? Palette.accent : .secondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Button {
                    onOpenSettings()
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(QuietButtonStyle())
                .accessibilityLabel("Open Pilot settings")
                .help("Open Pilot settings")

                Toggle("Pilot", isOn: Binding(
                    get: { engine.config.enabled },
                    set: { engine.setEnabled($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
            }
            .padding(.horizontal, compact ? 10 : 12)
            .padding(.vertical, compact ? 8 : 9)

            if engine.config.enabled {
                Rectangle()
                    .fill(Surface.faintHairline(scheme))
                    .frame(height: 0.5)

                if hasWarning {
                    HStack(spacing: 8) {
                        Text("Allow Accessibility to control your Mac")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Button("Allow…") {
                            engine.requestAccessibility()
                        }
                        .buttonStyle(MatteButtonStyle(prominent: true))
                    }
                    .padding(.horizontal, compact ? 10 : 12)
                    .padding(.vertical, compact ? 8 : 9)
                } else {
                    HStack(spacing: 6) {
                        TextField(
                            engine.hud.question != nil
                                ? "Answer Pilot's question first…"
                                : (compact ? "Ask Pilot… (or hold Right ⌥)" : "Ask Pilot to do something…"),
                            text: $commandDraft
                        )
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .disabled(engine.hud.question != nil)
                        .onSubmit { runDraft() }

                        if engine.isWorking {
                            Button {
                                engine.stopAll()
                            } label: {
                                Image(systemName: "stop.circle.fill")
                                    .font(.system(size: 17))
                                    .foregroundStyle(Palette.accent)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Stop Pilot")
                            .help("Stop Pilot")
                        } else {
                            Button {
                                runDraft()
                            } label: {
                                Image(systemName: "arrow.up.circle.fill")
                                    .font(.system(size: 17))
                                    .foregroundStyle(canRun ? Palette.accent : Color.secondary.opacity(0.35))
                            }
                            .buttonStyle(.plain)
                            .disabled(!canRun)
                            .accessibilityLabel("Run Pilot command")
                            .help("Run command")
                        }
                    }
                    .padding(.horizontal, compact ? 10 : 12)
                    .padding(.vertical, compact ? 8 : 9)
                }

                if let error = engine.lastError, !error.isEmpty {
                    Rectangle()
                        .fill(Surface.faintHairline(scheme))
                        .frame(height: 0.5)

                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 9.5))
                            .foregroundStyle(Palette.accent)
                        Text(error)
                            .font(.system(size: 10.5))
                            .foregroundStyle(Palette.accent)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .help(error)
                        Spacer(minLength: 4)
                        Button {
                            engine.lastError = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Dismiss error")
                    }
                    .padding(.horizontal, compact ? 10 : 12)
                    .padding(.vertical, 6)
                } else if !compact {
                    Rectangle()
                        .fill(Surface.faintHairline(scheme))
                        .frame(height: 0.5)

                    HStack(spacing: 6) {
                        Text("Right ⌥")
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(Surface.control(scheme))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .strokeBorder(Surface.hairline(scheme), lineWidth: 0.5)
                            )
                            .fixedSize()

                        if !engine.activeModelLabel.isEmpty {
                            Text(engine.activeModelLabel)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }

                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                }
            }
        }
        .background(shape.fill(Surface.card(scheme)))
        .overlay(shape.strokeBorder(Surface.hairline(scheme), lineWidth: 0.5))
        .shadow(color: .black.opacity(scheme == .dark ? 0.24 : 0.045), radius: 5, y: 1.5)
        .onAppear {
            engine.refreshPermissions()
        }
    }

    private func runDraft() {
        let trimmed = commandDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, engine.hud.question == nil else { return }
        commandDraft = ""
        engine.runCommand(trimmed)
    }
}
