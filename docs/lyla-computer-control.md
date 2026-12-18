# LYLA Computer Control (Beta) — Architecture & Escalation Design

LYLA Computer Control adds an **opt-in**, 100% local-first execution ladder (`T0–T4`) to Yap's LYLA assistant, adapting deterministic routing, Accessibility live-caching, and safety-gating ideas from [Glide](https://github.com/wrong-nebula/glide) (MIT License) while preserving every existing LYLA privacy and safety boundary.

## Opt-In & Precedence Guarantees

- **Disabled by default:** `Config.lylaComputerControlEnabled = false` (`lylaComputerControlMode = .assist`). Disabling `lylaEnabled` automatically revokes both `lylaAllowSend` and `lylaComputerControlEnabled`.
- **Built-in & approved LYLA commands always win:** `Hey Lyla, dictate ...`, `Hey Lyla, send message`, `Hey Lyla, confirm send`, `Hey Lyla, what's going on`, and user-approved custom hooks in `lyla-commands.json` take precedence. Pending send confirmations are never routed to computer control.
- **Emergency stop:** Double-tapping **`Esc Esc`** (within 450 ms) or saying **`"stop"` / `"cancel"`** immediately halts execution and clears any pending confirmation ticket.

## Escalation Ladder (`T0–T4`)

| Tier | Latency | Tokens | Modules | Responsibilities |
| --- | --- | --- | --- | --- |
| **T0** | `<5 ms` | `0` | `LylaControlRouter` | Deterministic grammar: scroll (English + multilingual), undo/copy/paste/tab/browser chords, window tiling (`left`, `right`, `maximize`, quarters, thirds, `"put Safari on the left half"`), repeat last action (`again`, `a little more`), chained commands (`select all, then copy`), emergency stop & confirm/deny |
| **T1** | `~5–16 ms` | `0` | `LylaAXLiveCache`, `LylaAXReader` | Push-based `AXObserver` + `NSWorkspace` live tree cache (1.5s TTL, instant invalidation on focus/window/destroy) + per-PID `AXMenuBar` title index; ranked label matching with ambiguity detection (`isUnique`) and cursor-free background `AXPress` |
| **T2** | `~5–20 ms` | `0` | `LylaWindowManager`, `LylaMacOSBridge`, `LylaControlExecutor` | Window resizing/tiling across displays, Spotlight search/launch, app launch/focus, Apple Shortcuts (`/usr/bin/shortcuts` with sanitized env), and `raycast://` deeplinks |
| **T3** | `~40–120 ms` | `0` | `LylaScreenCapturer`, `LylaVisionOCR`, `LylaFrameDiffer` | One-shot `ScreenCaptureKit` capture excluding password managers (`1Password`, `Bitwarden`, `Apple Passwords`, `Keychain Access`, `Dashlane`, `KeePassXC`) and Yap at the OS compositor level; Apple Vision ANE OCR fallback + `<1 ms` Accelerate 8×6 tile dHash for unchanged-frame skipping and visual stale-target checks |
| **T4** | `~150–300 ms` | Compact delta AX | `LylaEscalationPlanner` → `yap-mlx` (`Gemma 4 E2B`) | Delta-only AX + OCR digest (`LylaControlSnapshot.deltaDigest(from:)`) fed into Yap's existing local MLX model, emitting single-line DSL commands that **always** pass back through `LylaSafetyGate` |

## Deterministic `LylaSafetyGate` (Strictly Outside Any LLM)

Every OS input action passes `LylaSafetyGate.evaluate(...)` before execution:

1. **Hard-blocked (`.deny`):**
   - Locked screen, Secure Event Input active, or Accessibility permission revoked.
   - Password managers (`1Password`, `Bitwarden`, `Apple Passwords`, `Keychain Access`, `Dashlane`, `KeePassXC`, `SecurityAgent`, `loginwindow`) and user `ambientExcludedApps`.
   - Typing into or clicking any `AXSecureTextField` / `AXProtectedContent` element (and secure element values are never stored or included in AX digests).
   - Self-clicks onto Yap's own HUD/settings window frames or targeting Yap's own PID.
   - Disallowed URL schemes (only `http`, `https`, `raycast`, `x-apple.systempreferences`, `mailto`, `shortcuts` are permitted).
2. **Explicit single-use confirmation (`.confirm`) with stale-target re-verification:**
   - Sensitive UI labels (`send`, `submit`, `delete`, `remove`, `trash`, `pay`, `purchase`, `checkout`, `publish`, `post`, `approve`, `merge`, `sign out`, `quit`, `empty trash`, `revoke`, `format`, etc.).
   - Destructive shell strings (`rm -rf`, `sudo`, `mkfs`, `dd if=`, `curl ... | sh`, `git push --force`, `git reset --hard`, `drop table`, `chmod 777`).
   - High-risk chords (`Cmd+Q`, `Cmd+Backspace`, `Cmd+Shift+Backspace`, `Cmd+Opt+Esc`).
   - Before executing `"allow once"`, `consumeVerifiedConfirmation` enforces a 10-second TTL, single-use consumption, unchanged app PID & window title, non-secure focus, target position/label/enabled stability (`≤24 pt`), live AX hit-test agreement, and optional visual tile-hash stability.

## T4/T5 Local Model Comparison: Gemma 4 E2B vs Swooplet-Omni-2B

| Dimension | Gemma 4 E2B (4-bit MLX, Yap bundled runtime) | Swooplet-Omni-2B (Q4_K_M GGUF, optional user download) |
| --- | --- | --- |
| **Runtime in Yap** | Native `yap-mlx` helper (zero extra install) | Requires `llama-server` (`llama.cpp` b13368+) or future MLX port |
| **Disk / Peak RAM** | ~2.8 GB peak RAM (shared with Yap Dictation Polish & Read Aloud) | 1.39 GB disk (`1.10 GB` + `0.29 GB mmproj`), ~1.5–2.0 GB RAM on M1 |
| **License** | Gemma license (already integrated in Yap) | **LFM Open License v1.0** (commercial cap $10M USD/yr; weights only — never reuse Swooplet app code) |
| **T4 AX-list command speed** | ~60–260 ms via `yap-mlx` | ~150 ms median (text mode, cached AX list) vs ~240 ms (native audio) |
| **Grounding accuracy** | General-purpose multimodal/text LLM (not GUI-coordinate fine-tuned) | Post-trained on GroundCUA + AgentNet + macOS Screen2AX: **95.2%** typed commands (vs **89.4%** spoken), **83.8%** ScreenSpot-v2 desktop, **74.0%** GroundCUA, **72.1%** macOS Screen2AX (2-pass close-up) |

**Recommendation:**
- **Use Gemma 4 E2B (`yap-mlx`) as the default T4 delta-AX planner** because it is already resident in Yap for polish/rewriting, requires zero extra download or `llama-server`, and handles compact text-only AX/OCR digests cleanly.
- **Feeding Yap's warm Parakeet ANE transcript into `Swooplet-Omni-2B` (text+vision mode, bypassing its audio encoder)** is strictly better than Swooplet's native audio mode (+5.8 pp command accuracy: 95.2% vs 89.4%, and ~1.6× faster: 150 ms vs 240 ms) while keeping Yap's screen-context and CTC vocabulary boosting. It is a compelling **optional user-downloaded T5 vision-grounding backend** (for icon/canvas clicks where AX + Vision OCR fail), provided it stays strictly opt-in under LFM Open License v1.0 with zero Swooplet app code reused.
