# Contributing to Yap

Thanks for helping. Bug reports, fixes, and ideas are all welcome.

## Set up

You need macOS 14 or later on Apple Silicon, Node.js 20.11 or later, and the Xcode Command Line Tools.

```sh
git clone https://github.com/xrehpicx/yap.git
cd yap
node bin/yap.js start   # builds the app the first time
```

The app is built into `~/Library/Application Support/yap/Yap.app`, with Swift's build folder in `~/Library/Caches/yap/build`. `yap` fingerprints the native source and rebuilds whenever it changes, so after editing anything in `native/` just restart:

```sh
node bin/yap.js restart
```

`npm run build:app` rebuilds by hand.

`node bin/yap.js run` runs the app in the foreground with its log on your terminal. Permissions then belong to your terminal rather than to Yap, so you may be asked for them again.

## Signing

macOS ties the Microphone and Accessibility grants to the app's code signature. The build signs with the first **Developer ID Application** or **Apple Development** identity in your keychain, which keeps the grants across rebuilds. With neither, it falls back to an ad-hoc signature, and macOS asks again after every build. To choose an identity:

```sh
YAP_CODESIGN_IDENTITY="Apple Development: Your Name (TEAMID)" npm run build:app
```

## Tests

```sh
npm test
```

This runs the Swift tests in `native/Tests`: the formatter, hotkey parsing, and a render of every pill state. Formatter tests use real Parakeet transcripts as inputs. When you change a rule, add the transcript that motivated it.

To see how a change affects real speech without dictating:

```sh
say -o /tmp/test.wav --data-format=LEI16@16000 "First, refactor. Second, migrate."
node bin/yap.js transcribe /tmp/test.wav
```

`--raw` skips formatting, and `--runs 5` repeats the transcription to measure speed.

### Measuring a change on real recordings

`scripts/eval-wispr.py` scores Yap against a folder of recordings that each have a reference transcript, the terms that were on screen, and a `dev` or `test` label. It reports closeness (1 − word error rate) and timing on three tracks: audio only, audio with the screen as it was, and audio with 100 unrelated terms and code identifiers on screen. The third must match the first word for word: text on screen that nobody said should change nothing.

```sh
cd native && swift build -c release --arch arm64 && cd ..
scripts/eval-wispr.py --split dev --label my-change          # all three tracks
scripts/eval-wispr.py --split dev --tracks A --reuse-audio my-change --show 10   # text rules only, in a second
```

Work on `dev`, and run `test` once when the change is finished. Recordings and results stay in `~/Library/Caches/yap`; keep names and phrases from your own dictations out of the source and the tests.

## Images

Everything in `docs/images` is generated from code, so it stays in sync with the app:

```sh
swift scripts/make-icon.swift                                 # native/Resources/AppIcon.icns
swift scripts/make-icon.swift --preview docs/images/icon.png  # the README icon
YAP_DOCS_DIR="$PWD/docs/images" swift test --package-path native --filter DocsImagesTests
```

The last command renders the pill animation, the pill states, the menu bar glyphs, and the README artwork.

## Guidelines

- **Keep dictation instant.** Anything on the path from releasing the key to pasting must add no noticeable time. Measure with `yap logs`, which prints how long each take took to transcribe.
- **Match the design.** Visuals use paper, ink, and the orange caret (`#FF5A1F`).
- **Stay local.** No network calls beyond the model download, and no telemetry.
- **Write plainly.** Code comments, docs and interface text should be short and concrete.

## Pull requests

- Keep each pull request to one change, and say what it fixes and how you tested it.
- Run `npm test` before opening it.
- By contributing, you agree that your contribution is licensed under the Apache License 2.0.

## Releasing

See [RELEASING.md](RELEASING.md) for the end-to-end packaging, Developer ID signing, Apple notarization, GitHub Release publishing, and local `/Applications/Yap.app` reinstall workflow.

## Windows beta

The Windows beta lives in [`windows/`](windows/). It is a separate native app because the Mac implementation depends on Core Graphics, AVAudioEngine, Core ML, MLX, and Apple Accessibility.

On Windows, install the .NET 8 SDK and run:

```powershell
dotnet restore windows/Yap.Windows/Yap.Windows.csproj
dotnet build windows/Yap.Windows/Yap.Windows.csproj -c Release -r win-x64
dotnet test windows/Yap.Windows.Tests/Yap.Windows.Tests.csproj -c Release
```

Before opening a Windows PR, read [`windows/AGENTS.md`](windows/AGENTS.md) and [`windows/README.md`](windows/README.md). Separate CI results from real-device results. The real-device pass must include Right Alt and AltGr layouts, F9 and Ctrl+Shift+Space fallback bindings, Escape cancel, double-tap hands-free mode, microphone permission, clipboard restoration, sleep/wake, and measured first-take and warm-take latency.
