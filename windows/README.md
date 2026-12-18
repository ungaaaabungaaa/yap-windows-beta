# Yap for Windows beta

This folder contains the Windows beta companion for Yap. It keeps the same fast, local push-to-talk flow as the Mac app while using Windows-native APIs.

## Current beta scope

- Tray app with a small dark Yap status pill.
- Hold **Right Alt** to record. `F9` and `Ctrl+Shift+Space` are supported fallbacks.
- Low-level key hook with key-up handling, Escape cancel, a 360 ms double-tap grace window, and hands-free continuation.
- WASAPI microphone capture, resampled to 16 kHz mono for Whisper.
- Local Whisper Tiny, Base, and Small English models. Models are downloaded only when first used and cached in `%LOCALAPPDATA%\\Yap\\models`.
- System checks for Windows version, RAM, processor count, AVX2, microphone, and model fit.
- Clipboard paste with the previous clipboard text restored after insertion.

The first beta intentionally leaves Mac-only integrations out. This keeps the Windows download small and avoids shipping features that depend on Core ML, MLX, Apple Accessibility, Apple Calendar, or Apple audio capture.

## Build on Windows

Install .NET 8 SDK, then run:

```powershell
dotnet restore windows/Yap.Windows/Yap.Windows.csproj
dotnet build windows/Yap.Windows/Yap.Windows.csproj -c Release -r win-x64 --self-contained false
dotnet test windows/Yap.Windows.Tests/Yap.Windows.Tests.csproj -c Release
```

Run the executable from `windows/Yap.Windows/bin/Release/net8.0-windows/win-x64/`.

## Key binding details

Fn is not a dependable Windows global key. The beta uses Right Alt because it is available on standard PC keyboards and can be watched as a real key-down/key-up pair. The hook suppresses only the configured key while Yap records. AltGr layouts can use `Ctrl+Shift+Space` or F9 instead. Change the key in the Yap settings window and restart the app.

## Model policy

Yap recommends Base on a Windows PC with at least 8 GB RAM. Tiny is the fallback for 4 GB systems. The beta ships Whisper.net's accelerated CPU runtime and its no-AVX fallback. Whisper chooses the compatible runtime on the PC. Small requires 16 GB RAM. AVX2 is shown in the system check for diagnostics. A model that fails the system check is never loaded. This avoids a slow or unstable first take.

## Testing limits

The macOS checkout cannot execute this WinForms binary or validate keyboard hooks. GitHub Actions builds and tests it on `windows-latest`. A real Windows laptop is still required for microphone permissions, keyboard layout, clipboard behavior, and latency feedback before a stable release.

The beta archive keeps the Whisper native runtime beside `Yap.exe` under `runtimes/noavx/win-x64`. Keep that folder when moving the app. The archive keeps both the accelerated and no-AVX runtimes so Whisper can choose the compatible one on each CPU. A Visual C++ 2015–2022 x64 Redistributable may be required on a clean Windows install.

Completed transcripts are kept locally in `%LOCALAPPDATA%\\Yap\\history.jsonl` for recovery. The beta has no telemetry or cloud transcription. Delete this file to remove the local history.

Known Windows limits for this beta:

- The hook and paste path may not cross User Interface Privilege Isolation into an elevated app. Run Yap at the same privilege level as the target app.
- The beta archive is unsigned. Windows SmartScreen may show a warning until the project has a signed release.
- Right Alt is avoided on layouts that use AltGr. Use F9 or Ctrl+Shift+Space on those layouts.
