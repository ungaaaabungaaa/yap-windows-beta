# Windows beta contribution rules

## Scope

Keep the Windows app focused on fast local dictation. Preserve the same visible interaction as Mac: a quiet tray app, a small dark status pill, hold-to-talk, hands-free double-tap, and paste into the focused app.

## Key binding rules

- Do not use Fn as a default. Windows does not expose Fn as a stable application key.
- Default to Right Alt. Keep F9 and Ctrl+Shift+Space as documented fallbacks.
- Use key-down and key-up transitions. Do not poll keyboard state in a tight loop.
- Suppress only the configured key while recording. Do not swallow unrelated shortcuts.
- Escape must cancel a take. Keep a short stop grace period so a double tap can enter hands-free mode.
- Test AltGr and non-US layouts on a real Windows machine.

## Model rules

- Keep model downloads local and optional until first use.
- Run a system check before loading a model. Check RAM, CPU instruction support, Windows version, and microphone access.
- Recommend Base on 8 GB PCs and Tiny on smaller systems. Small is opt-in for 16 GB PCs. Never load a model after a failed fit check.
- Ship the accelerated Whisper runtime with the no-AVX fallback. Keep AVX2 as a capability signal and verify both runtime folders in packaging.
- Do not add a cloud transcription path to the beta.
- Keep model files under `%LOCALAPPDATA%\\Yap\\models` and use a partial file during downloads.

## UI rules

Use the Mac app's dark, quiet visual language. Avoid a large dashboard. Keep errors actionable and show the selected key and model in settings. Do not add telemetry.

## Validation rules

Run `dotnet test windows/Yap.Windows.Tests/Yap.Windows.Tests.csproj -c Release` and `dotnet build windows/Yap.Windows/Yap.Windows.csproj -c Release -r win-x64` on Windows. The macOS CI cannot prove Win32 hook, microphone, clipboard, or keyboard-layout behavior. Record those checks in the PR and label hardware checks separately from CI checks.

## PR context

The Windows beta replaces these Mac-only layers for the first release:

| Mac | Windows beta |
| --- | --- |
| Core Graphics event tap | `SetWindowsHookEx(WH_KEYBOARD_LL)` |
| AVAudioEngine | NAudio `WasapiCapture`, resampled to 16 kHz mono |
| FluidAudio/Core ML | Whisper.net with local GGML models |
| Accessibility paste | clipboard + `SendInput(Ctrl+V)` |
| Menu bar | `NotifyIcon` tray menu |
| SwiftUI pill | borderless WinForms status pill |

Windows feature parity is a later phase. Do not enable a Mac-only feature on Windows until it has a Windows-native implementation and a real-device test.
