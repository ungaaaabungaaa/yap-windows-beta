# Yap Tailscale Remote (iPhone Companion PWA) — Integration Plan

This document specifies a zero-App-Store, 100% local-first **Yap Tailscale Remote** companion adapted from [Glide](https://github.com/wrong-nebula/glide) (`Sources/GlideCore/Remote/`, MIT License), integrated with Yap's warm Parakeet Apple Neural Engine (ANE) pipeline and LYLA Computer Control (`T0–T2` + `LylaSafetyGate`).

## Security & Privacy Non-Negotiables

1. **Opt-in only (off by default):** Disabled in `Config` (`remoteEnabled = false`). Never starts a listener unless explicitly enabled in Settings.
2. **Strict bind-host validation (`YapRemoteAuth.isAllowedBindHost`):**
   - Only `127.0.0.1` / `::1` (recommended, proxied by `tailscale serve --bg --https=443 http://127.0.0.1:<port>`) or a strict Tailscale CGNAT (`100.64.0.0/10`) / ULA (`fd7a:115c:a1e0::/48`) interface is permitted.
   - Wildcard (`0.0.0.0`, `::`), LAN (`192.168.*`, `10.*`), and public IPs are unconditionally rejected before creating `NWListener`.
3. **Keychain pairing + Tailscale identity allowlist:**
   - 60-bit cryptographically random pairing code (`XXXX-XXXX-XXXX`, 32-char unambiguous alphabet) stored in macOS Keychain (`SecItemAdd` / `SecItemCopyMatching`).
   - Constant-time token/cookie comparison (`constantTimeEquals`), short-lived `HttpOnly; SameSite=Strict; Secure` session cookies (12h TTL), per-peer brute-force lockout (5 failures → 30s lockout), and optional `Tailscale-User-Login` header allowlist when served behind `tailscale serve`.
   - Instant **Rotate Token** button revokes all sessions and drops every active WebSocket immediately.
4. **Password-manager & lock-screen isolation:**
   - Screen capture (`SCStream`) excludes password managers (`1Password`, `Bitwarden`, `Apple Passwords`, `Keychain Access`, `Dashlane`, `KeePassXC`) and user `ambientExcludedApps` at the macOS WindowServer compositor level.
   - `YapRemotePowerMonitor` watches `com.apple.screenIsLocked` / `CGSSessionScreenIsLocked`; when locked, screen streaming stops and all remote commands/taps are rejected cleanly with a deep link (`vnc://<magicdns>`) to Apple Screen Sharing over Tailscale for manual unlock.
5. **Same `LylaSafetyGate` boundary:** Every remote utterance, tap, or keystroke passes through `LylaSafetyGate` (strictly outside any LLM) with single-use confirmation and stale-target re-verification.

## Architecture Overview

```mermaid
flowchart LR
    iPhone["iPhone Safari PWA<br/>(Add to Home Screen)"] -->|"HTTPS / WSS<br/>Tailscale Serve"| Server["YapRemoteServer<br/>NWListener (127.0.0.1:7842)"]
    Server -->|"0x10 Int16 16kHz PCM"| STT["Yap Warm Transcriber<br/>(Parakeet / Fluid Speech Pro ANE)"]
    STT -->|"Transcript"| LYLA["LylaControlEngine<br/>(T0–T2 + LylaSafetyGate)"]
    LYLA -->|"confirm / risk card"| Server
    Server -->|"Allow Once / Deny / Stop"| iPhone
    SCK["SCStream (damage-driven)<br/>excludes password managers"] -->|"0 B/s when idle"| Enc["Tier 1: TileDiffEncoder<br/>Tier 2: VideoToolbox H.264/HEVC<br/>Tier 3: Semantic AX Tap List"]
    Enc -->|"0x01/0x02 tiles or 0x03/0x04 NAL"| Server
```

## Module Breakdown (Proposed `native/Sources/yap-helper/Remote/`)

| Module | Responsibility | Adapted From (MIT) |
| --- | --- | --- |
| `YapRemoteAuth.swift` | Bind-host allowlist (`127.0.0.1` / `100.64.0.0/10` / `fd7a:115c:a1e0::/48`), Keychain 60-bit pairing token, `RemoteSessionStore` with constant-time compare & rate limiting | `RemoteAuth.swift` |
| `YapTailscaleHelper.swift` | Detects `tailscale` CLI, reads `tailscale status --json` (MagicDNS name, Tailnet IP, `vnc://` URL), toggles `tailscale serve --bg --https=443 http://127.0.0.1:<port>` | `TailscaleHelper.swift` |
| `YapRemotePowerMonitor.swift` | `IOPMAssertion` keep-awake strictly while ≥1 iPhone client is connected (0 battery drain when idle), display wake via `IOPMAssertionDeclareUserActivity`, lock-screen detection | `MacPowerMonitor.swift` |
| `YapRemoteMirror.swift` | 3-tier `0 B/s` idle screen preview: (1) damage-driven `TileDiffEncoder` (`0x01` keyframe + `0x02` dirty JPEG tiles using `SCStream` `dirtyRects` + SIMD exact pixel diff), (2) `VideoToolboxEncoder` hardware H.264/HEVC (`0x03` AVCC/HVCC + `0x04` access units for WebCodecs `<canvas>`), (3) zero-pixel Semantic AX Tap List (`LylaAXLiveCache`) | `TileDiffEncoder.swift`, `VideoToolboxEncoder.swift`, `ScreenCapturer.swift` |
| `YapRemoteServer.swift` | Zero-dependency `Network.framework` (`NWListener`) single-port HTTP + RFC 6455 WebSocket server; routes `0x10` 16 kHz Int16 PCM directly to Yap's warm `Transcriber` actor (dictation OR LYLA computer-control mode) and streams inline `Allow Once / Deny / Stop` approval cards | `RemoteServer.swift`, `WebSocketFraming.swift` |
| `YapRemotePWA.swift` | Inline standalone iPhone Safari PWA (`manifest.webmanifest`, touch-friendly push-to-talk bar streaming `AudioWorklet` 16 kHz PCM, 3-tier mirror switcher, inline SafetyGate approval banner, and red emergency `STOP` button) | `RemotePWA.swift` |

## Wire Protocol (Single-Port HTTP + Binary/JSON WebSocket)

### HTTP Endpoints
- `GET /`, `/manifest.webmanifest`, `/icon.svg`, `/healthz` — static PWA shell (no screen data, no secrets).
- `POST /api/pair` — exchanges 60-bit pairing code for `HttpOnly; SameSite=Strict` session cookie (`yap_sid`).
- `GET /api/me` — returns auth status, Tailscale login, `MacAvailabilityState`, and `vnc://` unlock link.
- `POST /api/logout` — clears session cookie.
- `GET /ws` — authenticated WebSocket upgrade (cookie or `Authorization: Bearer`).

### WebSocket Frames
- **Client → Mac (Binary):**
  - `0x10` + Int16 little-endian 16 kHz mono PCM frames (push-to-talk from iPhone Safari `AudioContext` / `AudioWorklet` → converted to `[Float]` and fed into Yap's already-warm `Transcriber` on ANE, avoiding any extra model RAM!).
- **Client → Mac (JSON):**
  - `{"type": "voice_end", "mode": "lyla" | "dictate"}` — flushes buffered PCM into Yap's `Transcriber`, then either pastes formatted dictation (using Yap's `Formatter` + `Inserter`) or runs `LylaControlEngine.handleUtterance(...)`.
  - `{"type": "confirm", "id": "<uuid>", "allow": true | false}` — resolves a pending `LylaSafetyGate` confirmation ticket (still re-verifying target freshness before execution).
  - `{"type": "stop"}` — immediate remote kill switch (`LylaControlEngine.emergencyStop()` + clears PCM buffer; works even if locked or mid-command).
  - `{"type": "mode", "tier": "tiles" | "video" | "semantic"}`, `{"type": "wake"}`, `{"type": "tap", "nx": ..., "ny": ...}`, `{"type": "scroll", ...}`.
- **Mac → Client (Binary, `0 B/s` when idle):**
  - `SCStream` drops non-`.complete` frames; `TileDiffEncoder` returns `nil` when unchanged.
  - `0x01` full JPEG base frame; `0x02` dirty-tile patch batch; `0x03` H.264/HEVC config atom; `0x04` hardware-encoded NAL unit.
- **Mac → Client (JSON):**
  - `{"type": "transcript", "text": "...", "latencyMs": 42}`
  - `{"type": "approval_required", "id": "<uuid>", "action": "click \"Send\"", "reason": "...", "riskLevel": "high", "expiresInSec": 10}` — renders inline **Allow Once / Deny** banner on iPhone.
  - `{"type": "elements", ...}` (for Semantic Tap List tier) and `{"type": "power", ...}` (awake / displayAsleep / locked).

## Phased Rollout

1. **Phase A — Auth, Power & Voice-Only Remote (lowest risk):** Ship `YapRemoteAuth`, `YapTailscaleHelper`, `YapRemotePowerMonitor`, and `YapRemoteServer` with Semantic Tap List + 16 kHz PCM WebSocket streaming into Yap's warm `Transcriber` + inline `Allow Once / Deny / Stop` cards. No Screen Recording permission required.
2. **Phase B — `0 B/s` Idle Screen Preview:** Add `TileDiffEncoder` (using ImageIO or optional vendored fast JPEG) and `VideoToolboxEncoder` backed by password-manager-excluding `SCStream`.
3. **Phase C — Settings UI & QR Pairing:** Add opt-in **Remote Access (Tailscale · Beta)** section in Yap Settings showing MagicDNS URL, one-click `tailscale serve` toggle, QR code / pairing token copy, Rotate Token, and live connected-client count.
