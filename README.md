<p align="center">
  <img src="docs/images/icon.png" width="128" alt="Yap app icon: a glowing orange text cursor with concentric pulse rings on obsidian">
</p>

<h1 align="center">yap</h1>

<p align="center">
  Hold a key, talk, let go. Your words land where you are typing.<br>
  Local ~50 ms dictation, bot-free meeting notes, Ambient timeline, and Voice DNA on Apple Silicon. Windows dictation beta source is available for testing.<br>
  <strong>Free forever. Never paid. On-device speech recognition.</strong>
</p>

<p align="center">
  <a href="https://yap.raj.how"><strong>Website &amp; Demo (yap.raj.how)</strong></a> ·
  <a href="https://github.com/xrehpicx/yap/releases/latest"><strong>Download Latest DMG</strong></a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/pill-dark.png">
    <img src="docs/images/pill-light.png" width="240" alt="The Yap pill: sound bars flowing into a blinking orange text cursor">
  </picture>
</p>

<p align="center">
  <a href="LICENSE"><img alt="License: Apache 2.0" src="https://img.shields.io/badge/license-Apache%202.0-blue"></a>
  <img alt="Free forever" src="https://img.shields.io/badge/price-free%20forever-22c55e">
  <img alt="macOS 14+ on Apple Silicon" src="https://img.shields.io/badge/macOS-14%2B%20%C2%B7%20Apple%20Silicon-lightgrey">
  <img alt="Windows beta" src="https://img.shields.io/badge/Windows-beta-orange">
  <a href="https://yap.raj.how"><img alt="Website" src="https://img.shields.io/badge/website-yap.raj.how-ff5a1f"></a>
</p>

<p align="center">
  <img src="docs/images/showcase-hero.png" width="900" alt="Yap multitrack meeting notes, live coding agent panel, and local dictation side by side on macOS">
</p>

- **Free forever. Never paid.** Native Swift, Core ML, and MLX under Apache 2.0. No account, no subscription, no paywalls, no telemetry — now or ever.
- **Local by default.** Dictation and on-device answers work offline after model downloads. Web search stays off until you choose click-only searches or automatic lookups of spoken questions.
- **Sub-millisecond key-up to paste — even with local AI polish.** Persistent KV/SSM prefix caching + exact greedy prompt-lookup speculative decoding (`yap-mlx`) + decoupled pre-key-up speculation push full AI-LLM-formatted dictation to **`0.2 ms` median** on Qwen 3.5 0.8B and **`~16 ms`** on Gemma 4 E2B at key-up (enabled by default, zero quality loss).
- **Built-in MLX local intelligence.** Ships with an isolated `yap-mlx` engine (no Homebrew setup) that auto-picks **Qwen 3.5 0.8B** on 8 GB Macs or **Gemma 4 E2B** on 16 GB+ Macs (with optional **LFM 2.5 8B-A1B MoE**) for dictation polish, titles, open-loop context, Read Aloud rewording, and Voice DNA personas — releasing RAM when idle.
- **Bot-free meeting notes & Nearby rooms.** Record Zoom, Google Meet, and Teams directly from your Mac (dual-channel mic + system audio, LocalVQE voice isolation, CAM++ speaker stitching, SenseVoice mood/sound cues, and playable speaker voice samples). Pair nearby Macs over local Wi-Fi with **Yap Chime** and automatic meeting-scoped Voice ID sync.
- **LYLA assistant (Beta).** Opt into hands-free dictation and screen reading in Settings → Ambient. Voice-confirmed sending has its own switch.
- **Ambient timeline & contextual Open Loops.** Opt-in passive conversation capture that keeps AirPods in full-quality audio, splits long episodes into clean chapters, tracks promises with surrounding turn context, and includes one-click Privacy Mute and Forget.
- **Live search (Beta).** See local answers while you speak and optionally search the web from the chip. Turn it on in Settings → Ambient.
- **Voice Vibes & Voice DNA.** Total speaking time, speaking pace (WPM), turn length, talk share, peak hours, signature phrases, an on-device LLM persona, and a print-grade share card.
- **Built for developers & agents.** CLI (`yap`, `yap loops`), Auto-Send for Claude Code / Cursor / Slack, 13 local lifecycle hooks with Keychain HMAC approval & sealed response actions, dynamic per-meeting agent UI panels, and local Read Aloud (`yap speak`).

## Install

Requires macOS 14+ on Apple Silicon.

### Download the macOS app (recommended)

Grab the latest Apple Silicon DMG from **[yap.raj.how](https://yap.raj.how)** or the **[GitHub Releases page](https://github.com/xrehpicx/yap/releases/latest)**, drag **Yap.app** to **Applications**, and open it.

The DMG bundles the 65M Core ML formatting tagger, the 22M self-repair model, the CED-Tiny sound tagger, and the `yap-mlx` Metal engine inside `Yap.app`. During onboarding, Yap asks for two permissions and lets you start background downloads for your local speech, mood, noise-cleanup, and MLX models:

- **Microphone**, to hear you.
- **Accessibility**, to notice the hotkey, read screen context when enabled, and paste into the app you are using.

### Build from source (CLI)

If you prefer building locally (requires Node.js 20.11+ and Xcode Command Line Tools via `xcode-select --install`):

```sh
npm install -g github:xrehpicx/yap
yap start
```

`yap doctor` checks the whole setup and tells you what to fix. `yap install` starts Yap at login. To update from source, run the install command again; the next `yap` command rebuilds the app.

## Use

Hold **fn**, speak, release.

| Where your cursor is | What happens |
| --- | --- |
| A text field | The text is pasted there. Your clipboard is left as it was. |
| Nothing editable | The text is copied, and the pill says **Copied ⌘V to paste**. |
| An app that hides its text fields (some Electron apps and terminals) | Yap pastes and also leaves the text on the clipboard, so nothing is lost. |

Press **Esc** while recording to cancel. If a dictation went somewhere unexpected, find it under **Recent Dictations** in the menu bar, or run `yap history`.

### Hands-free

**Double-tap fn**, or tap **Space** while holding it. Let go and keep talking; stop with the button on the pill or another tap of fn. Double-tapping works with whatever your dictation key is, including shortcuts and mouse buttons; Space only works with keys like fn and Right ⌥ that are held on their own.

<p align="center">
  <img src="docs/images/art-hands-free.png" width="880" alt="Hold fn and tap Space, then keep talking; the pill shows a stop button">
</p>

### Auto-send

Yap can press Return after pasting, so dictating into Slack or Claude Code sends the message. In the menu bar choose **Auto-Send**, then the app in front or **In Every App**. From the terminal: `yap send add Slack`.

<p align="center">
  <img src="docs/images/art-auto-send.png" width="880" alt="A dictated reply sent straight into a chat">
</p>

## Screen context

Parakeet has never heard of your teammates or your stack. When you start talking, Yap reads the words visible in the front window and picks out the unusual ones: names, products, identifiers. If the transcript contains something that looks like a mishearing of one of them, Yap checks it against the audio with a second, small model and corrects it only if the sound agrees.

| On screen | Parakeet heard | You get |
| --- | --- | --- |
| Supabase, Vercel | "the superbase and Versal migration" | the Supabase and Vercel migration |
| shadcn | "a PR in the Shaden repo" | a PR in the shadcn repo |
| FluidAudio | "whether Fluid Audio runs" | whether FluidAudio runs |

Phrases on screen are also matched by sound: with `yap logs` visible, "Yeah, plugs" becomes yap logs, and "open div" becomes open diff. A single ordinary word is never swapped for another, so "the locks" stays "the locks" even with "the logs" on screen.

Identifiers are matched by their letters and digits: with `RE-727` or `python3` on screen, saying "re seven two seven" or "python three" gives exactly `RE-727` or `python3`, instantly.

Everyday words are only replaced when the audio strongly suggests it: "refactor" stays "refactor" even with React on screen, while "change lock" becomes changelog. Reading the screen happens while you talk, so dictations with nothing to correct are exactly as fast as before; a dictation that does get a correction takes about 150 ms longer. The screen text stays in memory and is never stored or logged.

Words you always want recognised, whatever is on screen: `yap config set vocabulary '["xrehpicx", "Pooja"]'`. Turn screen reading off with **Use Screen Context** in the menu bar or `yap config set screenContext false`. The first time it is used, Yap downloads the small model it needs (106 MB).

## LYLA assistant (Beta)

Enable Ambient recording and “Listen for voice commands” in Settings → Ambient. Allow microphone and Accessibility access. The assistant uses the existing Ambient microphone and local dictation model. Ambient can retain what you say, including commands and drafts. Other people and recordings can trigger it. Use it in private and keep sending off in shared spaces.

- Focus an empty editable field and say “Hey Lyla, dictate I’ll arrive in ten minutes.”
- Say “Hey Lyla, what’s going on?” to hear the latest accessible reply or visible text in the focused window. Say “Hey Lyla, stop” to interrupt. This requires macOS 15+, “Use what’s on screen” in Dictation, and an installed local voice (Phonon or Caramel-2). Some apps expose only part of a conversation.
- If you separately enable voice-confirmed sending, check the recipient and draft. Say “Hey Lyla, send message” within 30 seconds, then “Hey Lyla, confirm send” within 8 seconds of the prompt. “Hey Lyla, cancel” leaves the draft in place. Only apps with an identifiable Send button beside the same field are supported.

### Caramel-2 narration (Beta)

On Apple silicon with macOS 15 or later, open **Settings → Models → Individual Models → Read Aloud Voice**. Choose **Caramel-2 (Beta)** and click **Download**. Setup requires [uv](https://docs.astral.sh/uv/getting-started/installation/) and around 4 GB of free space for a separate Python environment and 2.4 GB of model files. Pick an English voice and click **Test voice**.

**Automatic tone and pauses** uses a brisk, conversational delivery and adds short pauses at changes of thought. Switch it off for neutral delivery. The choice applies to Read Aloud, Narrate screen and saved voice messages. Caramel runs locally and can take a few seconds to start. If it cannot start, Yap tries Phonon. Private LYLA commands can use only installed voices. Playback stops on a mid-sentence failure so you don't hear the same passage twice.

To save a sample without playing it, run `yap speak "Your meeting starts in five minutes. Want me to read the notes?" --tts-engine caramel --speaker female --output sample.wav --no-play`. Use `--speaker male` for the other voice or `--no-auto-delivery` for neutral speech.

### Custom commands

Open **Settings → Ambient → LYLA assistant → Manage Commands**. Enter a phrase like “open Calendar”, choose an app, website, Apple Shortcut or shell command, then try the phrase in **Test without running**. After approval, switch to another app and say “open Calendar.” The phrase works on its own. Turn on **Require “Hey Lyla” first** for any command that needs it, or add `--require-wake` in the CLI. Built-in dictation, reading and send commands still start with “Hey Lyla”. Keep Event Hooks enabled in Settings → Agents.

Under **Who can trigger**, choose **Anyone** (default), **Only me** or an enrolled speaker. On macOS 15+, Yap compares the command locally with the chosen Voice ID after the words match. A missing profile, an unavailable model or an uncertain match blocks the command. Use a longer phrase if one word is too short to verify. Voice ID can mistake similar voices or replayed audio for the selected speaker. This setting applies only to custom commands.

For a custom reading command, choose **Narrate screen** and enter “what is this” with **Exact** matching. Leave **Require “Hey Lyla” first** off to use that phrase alone. It uses the same focused-window reader as “Hey Lyla, what’s going on?” and requires **Use what’s on screen**. Choose **Read text aloud** to speak a fixed message instead, even with screen context off. Both actions use the local voice on macOS 15+. Say “Hey Lyla, stop” to interrupt.

**Exact** uses the whole phrase. **Semantic** recognizes a limited set of English paraphrases on this Mac. The minimum score is a rule setting. At 0.98 you can add “please”, at 0.94 “launch Calendar” works, and at 0.90 you can also reorder “turn on the lights” to “turn the lights on”. A score of 1.00 requires the same words. Numbers and named targets must match. Exact matches win and ambiguous paraphrases do nothing.

Agents can propose and preview a command from the CLI. Replace `yap` with `/Applications/Yap.app/Contents/MacOS/Yap` on a DMG-only install.

```sh
yap lyla add --id calendar --phrase "open Calendar" --app Calendar --match semantic --threshold 0.94
yap lyla test "launch Calendar"
yap lyla status
yap lyla speakers
yap lyla add --id notes --phrase "open my notes" --app Notes --speaker me
yap lyla add --id screen --phrase "what is this" --narrate-screen
yap lyla add --id reminder --phrase "packing checklist" --speak "Wallet, keys, phone."
yap lyla test "what is this?"
yap lyla help
```

If a command seems silent, check **Manage Commands** or run `yap lyla status`. It reports listener state and recent outcomes since LYLA started, without saving speech or screen contents in diagnostics. Background conversations can obscure the phrase. Pause other audio and say the command on its own.

Use `--speaker ID` for another saved speaker. `--replace` preserves the current speaker unless you specify a new one or `--speaker anyone`. Text tests check the phrase only. New and edited proposals need approval in Yap. The test includes enabled proposals and never runs actions. Approved actions run immediately when triggered. By default, anyone nearby or a recording can trigger them. Choose distinctive phrases. Even Exact can trigger on everyday speech like “sounds good”. For common phrases, enable **Require “Hey Lyla” first**. Shell commands run as you with a 30-second timeout. Spoken text is never inserted into the action. Keep sensitive operations behind a separate confirmation in your Shortcut or script.

## Live search (Beta)

In **Settings → Ambient**, enable Ambient recording, download the local Parakeet model if prompted (about 214 MB), then turn on **Live search**. Yap listens for short English questions such as “What is a lunar eclipse?” and checks your Mac’s dictionaries and a small built-in reference. Turn on **Also suggest related topics** to include phrases from ordinary conversation. Expand the chip to read the entry or dismiss it with ×. Nearby speakers can also trigger a result. There’s no wake word or spoken response.

In **Settings → Meetings**, **Live search for meeting questions** is a separate opt-in. It checks recent committed captions from any speaker in a recorded meeting. Pick **On device** for local results or **Web on click** to also offer a browser search. Meeting questions never trigger automatic web requests. This mode skips Nearby rooms and saved conversations.

**On-device answers** is on by default within Live search. If there’s no reference match, the downloaded Gemma 4 E2B model can answer short English questions offline when selected. Try “How many moons does Mars have?” Yap asks the model to skip uncertain answers and filters requests for current information. It can still make mistakes. Other selected local models can summarize retrieved sources. Turn this switch off to skip AI generation.

**Web search** has three settings. Existing web users keep **On click**.

- **Off** (default) keeps searches on this Mac.
- **On click** lets you review the suggested query in the expanded chip. Click **Search with DuckDuckGo** to open full results in your browser. You can pick Google, Bing or Brave Search instead.
- **Automatic answers** sends short, stable factual questions to DuckDuckGo Instant Answers and English Wikipedia before generating an answer, even when there’s an offline reference match. The chip shows a source passage or a summary from your local model. Expand it to check the source or open full results with your chosen browser search engine. These reference sources have limited coverage. Requests for current information like prices and weather stay click-only.

Automatic searches can include speech from people nearby. Filters for sensitive and personal questions can miss things. Use **Off** or **On click** for private conversations. Search providers and browsers may retain queries. Yap sends query text only. It never includes audio, saved passages or generated answers in a lookup.

**Only my voice · Include saved conversations** requires your Voice ID and macOS 15 or later. It checks short windows of your voice before searching. A match from Ambient shows a generic chip. Choose **Open saved moment** to read the passage in Yap. The search covers up to 2,000 turns from up to 24 recent saved Ambient sessions, with a 16 MiB transcript budget. It uses pinned recordings and individual bookmarked turns. It skips vault, collaborative, paused and peer-redacted sessions. Voice checks can miss speech or misidentify a speaker. Use this in a private space.

Search uses the existing Ambient mic and pauses for dictation, playback and privacy mute. Yap keeps partial queries in memory. Only the Search button opens the query in your browser. The regular Ambient recording and retention settings still apply. The model runs locally and can increase memory and battery use.

## Meeting notes, Ambient & Voice Vibes

Yap records Zoom, Google Meet, Microsoft Teams, or any call straight from your Mac — capturing your mic and system audio on separate channels without inviting a bot into the meeting.

<p align="center">
  <img src="docs/images/meeting-multitrack.png" width="880" alt="Yap multitrack meeting timeline with per-speaker lanes and transcript">
</p>

- **Meeting briefs** use the local model to summarize longer meetings, decisions, open questions, action items and scheduled events. Yap skips Ambient recordings and meetings that already have a custom agent panel.
- **Apple Reminders and Calendar** are available from the brief. Add open tasks to your default list or add scheduled events to Calendar. Under **Settings → Meetings**, optionally add just your own tasks from new briefs automatically and sync completion or reopening in both directions. Both options start off. Check the names and dates the model suggests. Calendar stays manual, and edits and deletions stay separate. Your Apple accounts may sync exported items to other devices.
- **LocalVQE voice isolation, CAM++ stitching & tiered Voice ID** (`Mayank ?`) with 1-click Confirm / Switch / Unknown and playable voice samples right inside the speaker dialog.
- **Nearby rooms with Yap Chime:** pair nearby Macs over local Wi-Fi using a 0.8 s audible room check (with 2-word spoken fallback), fuse multi-mic audio, and automatically sync only the speakers in that room.
- **Ambient timeline & contextual Open Loops:** opt-in passive capture with a dedicated conversation reader, 90 s chapter scoping, compact promise pills with turn-context popovers, Privacy Mute, and one-click Forget.

<p align="center">
  <img src="docs/images/ambient-conversation.png" width="880" alt="Yap Ambient focused conversation view with chapter pills, speaker voice samples, and highlighted Open Loop">
</p>

- **Voice Vibes & Voice DNA:** combines SenseVoice tone tagging with speaking pace (WPM), turn length, talk share, peak hours, signature phrases, and a locally generated MLX persona you can export as a crisp editorial print card.
- **Brief** opens on speaking time. Choose Participation, Delivery, Curiosity or Tone, or use Edit pins to save one to three stats per source. Switch back to My pins after exploring a preset. The cards button opens the original layouts, mood scan and sharing.
- **Rhythm** lines up your stats by date. Select a bar in Brief, drag across a range or use Shift with the arrow keys. Escape clears a selection. Open a conversation from the list to check its source. Gaps mean no usable sample.
- **People** compares you with one speaker only in shared conversations with at least 15 seconds of speech. Filter by group size or view the speaker’s own Brief. Unnamed voices count toward airtime. Rates require three shared calls and enough data for each person. A quiet voice still contributes its recorded time.
- **Speaking trends.** Open Trends from Voice cards or a speaker’s profile. Choose a day, week or month view for pace, time, airtime, words per turn, questions or chill. Time estimates speech from finalized, timed conversation turns, including short and solo calls. Overlaps by the same person in a call count once. Standalone dictations are separate. The tick on each airtime bar shows an equal split for the speakers heard on those calls. Periods without records are omitted. Trends use local, readable conversations grouped by start date. Your dictations from the latest 1,000 history entries are separate. Editing or removing source records changes the report.

<p align="center">
  <img src="docs/images/voice-vibes-card.png" width="760" alt="Yap Editorial Print Voice Vibes share card with Voice DNA metrics and circle WPM">
</p>

- **Agent panels & Hooks v2:** coding agents (Claude Code, Codex, custom scripts) read local transcripts, render interactive panels inside Yap, and subscribe to 13 HMAC-approved lifecycle events (`open_loop.changed`, `ambient.alert`, `voice.command`, `dictation.analyzed`, `privacy.forgotten`, and more) with sealed response actions (`notify`, `hud`, `speak`, `annotate`, `open`).

## Formatting

Parakeet already writes punctuation, capitals and numbers ("$25", "3 o'clock"). Yap tidies what it leaves verbatim.

<p align="center">
  <img src="docs/images/art-formatting.png" width="880" alt="A spoken sentence with a filler word becomes a clean bulleted list">
</p>

| You say | You get |
| --- | --- |
| "Um, so we should, uh, ship it" | We should ship it |
| "The the build failed" | The build failed |
| "It should like be able to, like, retry" | It should be able to retry |
| "Enable it for the ta enable it for the workspace" | Enable it for the workspace |
| "It took thirty-five minutes" | It took 35 minutes |
| "I need three things from the store: milk, eggs and bread" | I need three things from the store:<br>- Milk<br>- Eggs<br>- Bread |
| "Three things. One milk, two eggs, three bread." | Three things:<br>1. Milk<br>2. Eggs<br>3. Bread |
| "First, refactor. Second, migrate." | 1. Refactor<br>2. Migrate |
| "Dear team, new paragraph, it shipped, new line, thanks, Raj" | Dear team,<br><br>It shipped.<br>Thanks, Raj |
| "Meet at five, scratch that, meet at six" | Meet at six |
| "Does it pass question mark" | Does it pass? |
| "Look at seven two seven, it's a four oh four" | Look at 727, it's a 404 |
| "The window is one twenty eight k" | The window is 128k |

"Like" stays where it means something ("feels like", "I like", "something like this"). Deterministic text rules handle restarts, spoken commands, emails, paths, and lists in under a millisecond; then a bundled 65M int8 Core ML token tagger handles nuanced disfluencies, quotes, and paragraph breaks without rewriting or hallucinating words. In supported Markdown/chat desktop apps (T3 Code, Claude, ChatGPT, Slack, Discord, Linear, Notion, Obsidian), unambiguous code filenames (`.env`, `Transcriber.swift`) and routes (`/pricing`) are wrapped in backticks, while shells, code editors, iMessage, and WhatsApp stay plain text. Turn formatting off with **Format Text** in the menu bar or `yap config set format false`.

## Menu bar

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/menubar-dark.png">
  <img src="docs/images/menubar-light.png" width="300" alt="Menu bar icons: ready, listening, transcribing, needs attention, off">
</picture>

Ready, listening, transcribing, needs attention (a permission is missing), and off. The switch at the top of the menu turns Yap off without quitting: the hotkey goes back to macOS, nothing reads the screen, and the microphone is released. The model stays loaded, so turning it back on is instant. Below the switch are the status, recent dictations, and switches for formatting, auto-send and sounds.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/pill-states-dark.png">
  <img src="docs/images/pill-states-light.png" width="300" alt="The pill while listening, listening hands-free with a stop button, transcribing, and after copying">
</picture>

The pill follows your system appearance: ink on paper in light mode, paper on ink in dark mode.

## Commands

| Command | What it does |
| --- | --- |
| `yap start` / `stop` / `restart` | Control the background app |
| `yap status` | Show state and permissions |
| `yap on` / `off` | Switch Yap on or off without quitting, like the menu's switch |
| `yap doctor` | Check the whole setup and say what to fix |
| `yap install` / `uninstall` | Start at login, or stop doing so |
| `yap hotkey [keys]` | Show the hotkeys, or set the main one |
| `yap hotkey add\|remove <keys>` | Add or remove another hotkey (up to five in all) |
| `yap send` | List auto-send apps; `send add <app>`, `send remove <app>`, `send all`, `send off` |
| `yap model [id]` | List models, or switch to one |
| `yap config` | Print the config; `config set <key> <value>` changes it |
| `yap ambient search "spare key" keys --through Friday --json` | Find any listed word or phrase in local saved Ambient speech. Filter by `--speaker`, `--on`, `--from` or `--through`. Get timestamps and surrounding turns with `--context`. |
| `yap transcribe <file>` | Use your dictation model, saved vocabulary, learned corrections, replacements and polish without reading the screen. `--vocab` adds hints. `--raw` skips automatic personalization, formatting and polish. `--json` returns both stages. |
| `yap download [model]` | Fetch a model ahead of time |
| `yap history [n]` | Show recent dictations, with what the model heard when formatting changed it |
| `yap loops [list\|complete\|dismiss]` | List or manage extracted Open Loops from the terminal |
| `yap hook <subcommand>` | Manage local event hooks (`list`, `test --dry-run`, `logs`) |
| `yap logs [-f]` | Show the log |

## Hotkey

`yap hotkey right_option`, `yap hotkey ctrl+opt+space`, `yap hotkey f18`.

You can have up to five hotkeys, and any of them starts a dictation. Add them in Settings (click + and press a key or click a mouse button; click a key to change it, or hover it to remove it; each preset chip adds or removes its key), or with `yap hotkey add right_option` and `yap hotkey remove right_option`. `yap hotkey` lists them, the main one first. The main one is what Yap's menu and hints show.

- A modifier on its own: `fn`, `ctrl`, `opt`, `cmd`, `shift`, or one side only, such as `right_option` or `left_command`.
- Modifiers plus a key: letters, digits, `space`, `tab`, `return`, `f1`–`f20`.
- A mouse button, alone or with modifiers: `middle_click`, `mouse_back` or `mouse_forward` (the side buttons), e.g. `yap hotkey add middle_click`. Yap takes that button over, so a middle-click hotkey no longer opens links in new tabs.

With a modifier-only hotkey, pressing any key other than Space while you hold it cancels the take, so shortcuts like fn+arrow keep working.

If you use **fn**, set System Settings → Keyboard → "Press 🌐 key to" to **Do Nothing**. `yap doctor` checks this.

## Configuration

Stored in `~/.config/yap/config.json`. Change it with `yap config set <key> <value>`; Yap restarts itself to pick it up.

| Key | Default | Meaning |
| --- | --- | --- |
| `hotkey` | `fn` | The main hotkey. See above |
| `extraHotkeys` | `[]` | Up to four more hotkeys that also start a dictation, e.g. `["right_option", "f18"]` |
| `mode` | `hold` | `hold` records while the key is down. `toggle` starts on one press and stops on the next |
| `model` | `fluid-speech-pro` | See below |
| `paste` | `auto` | `auto` pastes into text fields and copies otherwise. `always` always pastes. `clipboard` only copies |
| `format` | `true` | Apply the formatting rules above |
| `localPolish` | `true` | Use the built-in MLX local language model (speculative KV-cache + prompt-lookup decoding, ~0–16 ms at key-up; auto-picks `Qwen 3.5 0.8B` on 8 GB Macs or `Gemma 4 E2B` on 16 GB+ Macs) for grammar, self-correction, and app-aware tone |
| `localLLMModel` | `auto` | `auto`, `qwen3.5-0.8b`, `gemma-4-e2b`, `lfm2.5-8b-moe`, or legacy `lfm2.5-1.2b` |
| `sendApps` | `[]` | Bundle IDs of apps where Yap presses Return after pasting; `"*"` means every app |
| `screenContext` | `true` | Listen for unusual words visible on screen (see [Screen context](#screen-context)) |
| `vocabulary` | `[]` | Words to always listen for, such as names |
| `debug` | `false` | Also log the words picked from the screen, to see why a word was or was not corrected |
| `restoreClipboard` | `true` | Put your previous clipboard back after pasting into a text field |
| `trailingSpace` | `true` | Add a space after pasted text so consecutive dictations do not run together |
| `sounds` | `true` | Play a sound when recording starts and stops |
| `hud` | `true` | Show the pill at the bottom of the screen |
| `history` | `true` | Keep dictations in `~/Library/Application Support/yap/history.jsonl` |
| `replacements` | `{}` | Fix words the model gets wrong: `yap config set replacements '{"clod code": "Claude Code"}'` |

## Models

Yap runs Core ML speech models on Apple's Neural Engine via [FluidAudio](https://github.com/FluidInference/FluidAudio). They download from Hugging Face on first use. Switch anytime in Settings or with `yap model <id>`.

| Model | Languages | Download |
| --- | --- | --- |
| `fluid-speech-pro` (default) | 25 European languages | ~652 MB |
| `parakeet-v2` | English | ~450 MB |
| `parakeet-ultra` | 25 European languages | ~630 MB |
| `parakeet-v3` | 25 European languages | ~480 MB |
| `parakeet-unified` | English | ~600 MB |

Warm transcription time on an M4 Max (before pasting):

| Clip | `parakeet-v2` | `parakeet-ultra` | Apple SpeechAnalyzer |
| --- | --- | --- | --- |
| 5 s | 45 ms | 51 ms | 100 ms |
| 14 s | 65 ms | 75 ms | 277 ms |
| 29 s | 100 ms | 151 ms | 450 ms |

On the same clips v2 got every technical term right (Redis, Kubernetes, PostgreSQL, TypeScript). [docs/models.md](docs/models.md) has the full comparison, including why Yap does not use Whisper.

## Privacy

Audio is recorded only while you hold the hotkey (or during a hands-free take). Audio and screen context are processed on your Mac; audio is transcribed in memory and never uploaded. Transcripts stay on your Mac in `history.jsonl` unless you turn history off, and quick post-paste corrections are stored locally when edit learning is enabled. Yap has no analytics and no account.

The Accessibility permission is used to watch the hotkey, detect focused text fields, read screen context when enabled (skipping focused secure password fields), and paste text. Screen text stays in memory unless `debug` logging is turned on. Yap does not log keystrokes. See [SECURITY.md](SECURITY.md).

## Troubleshooting

- **Nothing happens when I hold fn.** Run `yap doctor`. Usually Accessibility is not granted yet, or "Press 🌐 key to" is set to something other than Do Nothing.
- **macOS asks for permissions again after updating.** Grants are tied to the app's code signature. Builds signed with a Developer ID or Apple Development certificate keep them. Ad-hoc builds (no certificate in your keychain) are asked again after every reinstall.
- **The text went somewhere else.** Open **Recent Dictations** in the menu bar, or run `yap history`.
- **A word on screen still comes out wrong.** Run `yap config set debug true`, dictate again, and `yap logs` lists the words Yap picked from the screen. If it is there, the transcript was too far from it to be sure; add a replacement for it.
- **A word keeps coming out wrong.** Add a replacement: `yap config set replacements '{"wrong": "right"}'`.
- **Something else.** `yap logs` shows what Yap did and how long each step took. Please include it when you [open an issue](https://github.com/xrehpicx/yap/issues).

## How it works

`yap` is a small Node CLI around `Yap.app`, a Swift menu bar app built from [`native/`](native). The app keeps the model loaded, watches the hotkey with an event tap, records with AVAudioEngine, transcribes with FluidAudio, formats the text, and pastes it. [docs/architecture.md](docs/architecture.md) walks through each step and the tricks that keep it fast.

## Contributing

Issues and pull requests are welcome. [CONTRIBUTING.md](CONTRIBUTING.md) covers building from source, running the tests, and regenerating the icon and images. Maintainers can follow [RELEASING.md](RELEASING.md) for signing, notarization, GitHub Releases, and local reinstalls.

## License

App code is licensed under Apache License 2.0; see [LICENSE](LICENSE) and [NOTICE](NOTICE). Speech models are downloaded separately and carry their authors' respective licenses.

## Credits

- [FluidVoice Labs](https://huggingface.co/FluidVoice-Labs/fluid-speech-pro-coreml) for Fluid Speech Pro Core ML.
- [NVIDIA Parakeet](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2) for the Parakeet speech models.
- [FluidAudio](https://github.com/FluidInference/FluidAudio) for the Core ML conversions and Swift runtime.
- [Wispr Flow](https://wisprflow.ai) for showing how good push-to-talk dictation can feel.

### Windows beta

A dictation-first **Windows beta** is available in this repository for source builds and CI testing. It keeps Yap's local, push-to-talk flow in a small Windows tray app.

[Read the Windows build guide](windows/README.md) · [See Windows beta builds](https://github.com/xrehpicx/yap/actions/workflows/windows-beta.yml)

- Hold **Right Alt** to dictate. Use **F9** or **Ctrl+Shift+Space** when Right Alt conflicts with an AltGr keyboard layout.
- The beta records 16 kHz mono audio and runs Whisper locally. It chooses Whisper Base on PCs with 8 GB RAM and Tiny on smaller systems. Small is available for 16 GB PCs.
- The first Windows beta is focused on dictation. Mac-only Core ML, MLX, meetings, Ambient, and Apple integrations stay on macOS.
- A real Windows machine is required for final microphone, keyboard-layout, clipboard, and latency checks.
