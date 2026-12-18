# Changelog

## Unreleased · Windows beta

- Added a Windows tray app with a Mac-like Yap status pill and local push-to-talk dictation.
- Added Right Alt by default, with F9 and Ctrl+Shift+Space fallbacks for AltGr and keyboard-layout conflicts.
- Added WASAPI capture resampled to 16 kHz mono, clipboard paste, Escape cancel, and double-tap hands-free mode.
- Added Tiny, Base, and Small local Whisper models with RAM, microphone, and capability checks.
- Added Windows CI, x64 beta packaging, contributor rules, and a Windows test suite.
- This beta is dictation-first. Mac-only meetings, Ambient, Core ML, MLX, and Apple integrations remain unavailable on Windows.

## 0.1.78 · Dec 18, 2026

- **LYLA Computer Control (Beta)** adds opt-in voice computer control, off by default under **Settings → LYLA assistant · Beta**. It pairs a local-first `<5 ms` T0 voice router (scrolling, editing and browser chords, window tiling, chained commands, repeat, app launch, Shortcuts, and `raycast://`) with push-based `AXLiveCache` UI and menu targeting that rejects ambiguous or stale targets.
- **Deterministic safety controls** run in `SafetyGate` outside any LLM: hard-blocking `AXSecureTextField`, password managers, Yap self-clicks, locked sessions, and disallowed URL schemes; requiring 10 s single-use confirmation tickets for sensitive actions, risky chords, and destructive shell patterns; supporting `Esc Esc` and `"stop"` emergency stops; and offering six modes (`Assist`, `Review`, `Background`, `Drive`, `Guide`, and `Dry Run`). Includes MIT attribution in `NOTICE` for patterns adapted from Glide.
- **FluidAudio `0.18.7`** upgrades from `0.18.4` with decode-time custom vocabulary biasing, tail-speech fixes, and tensor reuse.
- **Beta notes:** Requires Accessibility permission and Ambient listening. Tiers T0–T2 are active today, with T3/T4 screen-escalation modules staged for follow-up wiring.

## 0.1.77 · Dec 18, 2026

- **Live search (Beta)** now focuses on short spoken English questions and ranks relevant sentences and evidence more cleanly. Turn on **Also suggest related topics** in Settings → Ambient to include phrases from ordinary conversation.
- **Live search for meeting questions** is a separate opt-in in Settings → Meetings. Pick **On device** for local results or **Web on click** to open a browser search when you click it. Meeting questions never trigger automatic web requests.
- **Caramel-2 narration (Beta)** adds an opt-in local voice in **Settings → Models → Individual Models → Read Aloud Voice** on Apple silicon Macs running macOS 15 or later (separate download). Enable **Automatic tone and pauses** for Read Aloud, Narrate screen, and `yap speak --tts-engine caramel`. Phonon remains the default.

## 0.1.76 · Dec 16, 2026

- **WhatsApp dictation** keeps live previews append-only and verifies the final edit against the composer to prevent repeated endings. When the draft can’t be verified, Yap copies the dictation for review.
- **Formatting** cleans up more spoken false starts and approximate durations even when the optional polish pass misses its deadline.

## 0.1.75 · Dec 16, 2026

- **Meeting briefs** bring a summary, decisions, open questions, tasks and scheduled events into the meeting sidebar. Yap uses the local model on longer meetings and leaves custom agent panels alone.
- **Add to Reminders** saves open tasks to your default list. **Add to Calendar** adds scheduled events when you click it. Review names and dates before exporting.
- **Settings → Meetings** has two independent options for Apple Reminders. Automatically add tasks assigned to you in new briefs, or keep completion and reopening in sync for reminders added by Yap. Both start off. Titles, due dates and deletions stay separate. Your Apple account may sync exported items to other devices.
- **Mark as me** in the speaker editor or right-click menu lets you make a saved speaker your Voice ID. If you already have one, review the merge to keep your profile and combine compatible samples. Yap blocks unsafe merges and keeps uncertain labels unconfirmed.

## 0.1.74 · Dec 15, 2026

- **Vibes** opens with speaking time. Pick Participation, Delivery, Curiosity or Tone, or pin up to three stats of your own. Conversations and dictations keep separate pins. The top-right cards button opens your layouts and sharing tools.
- **Rhythm** lets you select a date or drag across a range to see the conversations and dictations behind a change. Use Shift and the arrow keys to extend your selection.
- **People** compares two speakers only in conversations they shared. Filter by one-on-one or group, see how much time other voices took, and open the original conversation. Sparse samples still show speaking time.
- **Live typing** can resume when recognition revises several earlier words and the draft stops advancing. Yap checks the active field and caret before recovering. It also checks for softer speech when an earlier preview goes stale.
- **Dictation** removes more unfinished restarts, including “it works pretty it works perfectly.”

## 0.1.73 · Dec 15, 2026

- **Ambient live search (Beta)** now offers Automatic answers. When you select it, Yap sends short factual questions to DuckDuckGo Instant Answers and English Wikipedia, then uses a local model to summarize a source for the chip. Expand to check the passage or open full results in your chosen browser search engine.
- Web search stays off by default. Previous web users keep On click. Nearby voices can trigger automatic searches and filters can miss private details. Choose Off or On click for private conversations.
- **Offline questions** use the downloaded Gemma 4 E2B model when selected. Yap asks it to skip uncertain answers. AI summaries and answers can still be wrong.
- **Live typing** checks the original draft again after manual input and gives rich editors more time to confirm a paste. It can preserve a corrected acronym when the final transcript agrees. If the draft cannot be verified, Yap keeps a clipboard backup.
- **Dictation** better protects ordinary phrases from being merged into similar code names on screen.

## 0.1.72 · Dec 15, 2026

- **Ambient live search (Beta)** can now answer short English questions using your downloaded on-device language model. Disable On-device answers in Settings → Ambient to keep only local references and any saved matches. AI answers can be inaccurate.
- **Optional web search** lets you review the suggested query in the expanded chip, then open results in your browser. DuckDuckGo is the default. Choose Google, Bing or Brave Search in Settings → Ambient. Web search is off by default and requires a click for each query.

## 0.1.71 · Dec 15, 2026

- **Live search (Beta)** surfaces a quiet, expandable result while you speak. Turn it on in Settings → Ambient. It matches English phrases against your Mac’s dictionaries and a small offline reference, without a wake word or web search.
- **Only my voice** adds matches from pinned Ambient conversations and bookmarked turns after a Voice ID check on macOS 15 or later. Open a match in Yap to see the passage. The chip keeps the transcript hidden.
- **Vibes** shows total speaking time for each person. Use Trends → Time for day, week and month totals, including short and solo conversations.

## 0.1.70 · Dec 15, 2026

- Screen context now protects everyday phrases such as “and it” from similar-sounding words elsewhere on screen.
- Long dictations get better sentence and paragraph breaks. Yap also preserves lowercase nouns after company abbreviations such as “Inc.” in “Acme Inc. workspace.”
- If live typing can only update the end of a draft, Yap checks for missed words earlier in the text before sending. If words still differ, it keeps a clipboard backup.

## 0.1.69 · Dec 15, 2026

- Learned spellings now check each repeated word separately. Short learned names need both strong audio evidence and nearby words from a previous correction. A later recognition pass can also correct an earlier preview even when both heard the same words.
- Live typing checks for text already in place and handles rich editors that report attachments, line breaks or trailing spaces differently. If Yap can’t verify the edit, it keeps a clipboard backup and explains why.

## 0.1.68 · Dec 15, 2026

- Close Speak an Image with one click, Escape, or **Cancel & Close** while an image is rendering or regenerating. Closing cancels that render and prevents a late result from replacing your clipboard.
- Settings now shows your saved model tier separately from free-space recommendations. If you haven’t picked a tier, Yap highlights the highest fully installed tier.

## 0.1.67 · Dec 15, 2026

- Dictation now finishes in one pass. If local polish runs late, Yap keeps the formatted text in place. Pressing Return during live typing or final transcription stops further automatic insertion and leaves the full text available to copy.
- Live typing posts words together as they arrive. The typing indicator updates immediately on release, and optional shimmer no longer holds up the next words.
- Todos filter out vague promises, questions and incomplete phrases, including older suggestions. Room conversations require a match to your speaker. On-device rewrites must keep the original action and use details from the conversation.

## 0.1.66 · Dec 14, 2026

- Click a speaker’s name in a transcript and choose **Mark only this turn as Unknown** to correct one line without changing the others.
- In **Hear this voice**, uncheck background audio or another person’s voice before saving or confirming. Unchecked turns become Unknown. Only the checked clips are eligible for Voice ID when you exclude a clip.
- New Voice ID clips remember their source turn. Correcting a turn removes its linked sample and prevents Yap from reusing a mixed voice sample.

## 0.1.65 · Dec 13, 2026

- Fixed missed one-word LYLA app commands when background speech makes the recording longer. With a speaker selected, Yap can use the recognized word’s timing to check both the word and the full recording against that speaker.
- If a noisy “Helium” command is misheard twice, Yap can retry locally with a short lead-in. Only an exact match to the full request can open the approved app.

## 0.1.64 · Dec 13, 2026

- LYLA now checks short, exact app names against both the whole recording and the word with its edges intact. This helps Voice ID when a word crosses microphone blocks. Other actions keep their existing speaker checks.
- For an enrolled “Helium” launcher, LYLA can retry a few isolated mishearings locally. The second pass still has to hear the exact name.
- Manage Commands now distinguishes an unrecognized phrase from a matched command blocked by the current window or speech level.

## 0.1.63 · Dec 13, 2026

- In LYLA’s Manage Commands, choose who can trigger each custom command. Pick Anyone, Only me or a saved speaker. Existing commands keep their settings.
- Voice ID runs locally on macOS 15+ after the phrase matches. Unclear voices and missing profiles skip the action. Longer phrases work best, and recordings can still match.
- Agents can list enrolled speakers with `yap lyla speakers` and propose commands with `--speaker me` or `--speaker ID`. Changes still need your approval.

## 0.1.62 · Dec 13, 2026

- LYLA checks short commands that fall across audio blocks. For noisy speech it can retry an exact one-word app launcher or two-word screen command locally, keeping the whole recording.
- Manage Commands shows the last listener check. Run `yap lyla status` for current state and session counts. These diagnostics keep no audio, transcripts or screen text.

## 0.1.61 · Dec 13, 2026

- LYLA now formats screen text for speech before reading it aloud. Both custom commands and “Hey Lyla, what’s going on?” handle Markdown, links, lists, units and version numbers locally. Saved messages keep their exact wording.
- Long passages now respect the voice model’s chunk limit even when punctuation comes late.

## 0.1.60 · Dec 13, 2026

- Open Trends in Vibes to compare your speech or a named speaker’s by day, week or month. Explore pace, airtime, words per turn, questions and chill using saved conversations. Your dictations appear separately.
- Choose Narrate screen in LYLA custom commands to hear the latest accessible reply or visible text in the focused window. Try “what is this” with Exact matching. “Hey Lyla” is optional.
- Choose Read text aloud to speak a message you save with the command. This works even with screen context off.
- Agents can propose either action with `yap lyla add --narrate-screen` or `--speak`. Review and approve it in Manage Commands.

## 0.1.59 · Dec 13, 2026

- Edit learned corrections in Settings → Vocabulary. Existing rules keep their context restrictions.
- Voice Vibes share cards now include matching local artwork when available. Sharing another speaker’s card can generate and save a cover for their vibe.
- See airtime and call counts alongside speaking pace. Vibes accounts for group size when describing participation.
- Circle rankings and awards now need 20 mood-tagged meeting turns, counting up to 15 per call toward eligibility. Early samples stay visible, and tied scores share a rank.

## 0.1.58 · Dec 13, 2026

- Live typing can resume after the recognizer changes several words. On release, Yap can replace a long draft in place when it can verify the exact text and selection.
- Fixed a missed spoken correction where two similar verbs ran together, as in “thanks for posting pasting it here.”
- “Mute myself” stays on across Nearby sessions and reconnects until you unmute. The menu still offers shorter mutes.
- Search saved Ambient conversations with `yap ambient search` by phrase, date and speaker, with timestamps and surrounding turns.
- `yap transcribe` now uses your dictation model, vocabulary and replacements by default. Use `--raw` to skip personalization and polish.
- Offline live typing runs fewer transcription passes during long pauses.
- Resource history now includes child processes that were missed and keeps its CPU measurements consistent while Settings is open.

## 0.1.57 · Dec 13, 2026

- Fixed a live typing bug that could drop everything you said after a pause. If Yap can’t safely finish the edit, it copies the full dictation and lets you know.
- Live typing shows words sooner and reuses a complete transcript when you release Fn.
- Fluid Speech Pro rechecks short dictations that sound like configured names, including “Helium,” when the first pass uses an unexpected spelling or alphabet.
- Fixed a crash when saving LYLA commands. The command editor now includes examples you can customize.
- LYLA recognizes shorter, quieter app commands more reliably. For common words, turn on “Require Hey Lyla” to avoid accidental launches.

## 0.1.56 · Dec 12, 2026

- Create hands-free commands in Settings → Ambient → LYLA assistant → Manage Commands. Run an Apple Shortcut, open an app or website, or run a fixed shell command.
- Say the whole command on its own or require “Hey Lyla” per command. Choose Exact or adjust how closely an English paraphrase must match. Test a whole phrase without running the action.
- Let an agent propose commands with `yap lyla add`. Review and approve new or changed actions in Yap before they can run.

## 0.1.55 · Dec 12, 2026

- Try LYLA in Settings → Ambient. Say “Hey Lyla, dictate…” in an empty field or “Hey Lyla, what’s going on?” to hear the focused window. Voice commands and voice-confirmed sending are separate opt-ins.
- Open Changelog from the Yap menu or Settings → General to search release notes offline.
- Hear more speech in Ambient speaker previews. Yap now ranks clips by how much speech falls inside the eight seconds you can play.
- Keep eligible Ambient audio when transcription fails, even across consecutive failures. Yap still skips audio it cannot safely check for muted speakers.

## 0.1.54 · Dec 12, 2026

- Switch tabs faster and keep the interface responsive while Yap prepares artwork, transcripts, search results and history.
- Listen before confirming a speaker in Ambient. Short, overlapping and provisional turns are available when clean samples are scarce. Unlocked recordings play from memory.
- Keep Nearby Ambient status consistent between Home and Ambient. Follow-ups now distinguish yesterday and older dates.
- Use the earlier-day arrow beside landscape artwork, see aligned cue rows and keep the original conversation layout with a softly blurred day cover.
- Fix stale meeting details, delayed conversation jumps, hidden-tab shortcuts and late unlock responses.

## 0.1.53 · Dec 12, 2026

- Yap uses less graphics memory during long Ambient sessions. Hidden tabs and background windows pause their animations.
- Idle transcription and language model helpers now release memory sooner.

## 0.1.52 · Dec 11, 2026

- Dictation recognizes more Apple product names and can learn from your Mac’s spelling dictionary, text replacements and repeated terms in Yap.
- Saying “send message” gives local text cleanup a little more time before Yap presses Return.
- Home keeps follow-ups above Meetings so the recording controls stay near the top.

## 0.1.51 · Dec 11, 2026

- Home puts meetings beside the recording controls and recent dictations. You can switch Home and Vibes layouts from their headers.
- Landscape covers fade into the window behind the controls. Yap keeps visited tabs ready when you switch back.

## 0.1.50 · Dec 11, 2026

- Fixed repeated clauses and broken contractions that could appear when you released the dictation key.

## 0.1.49 · Dec 11, 2026

- Reduced CPU use after meetings and improved cleanup as you finish dictating.

## 0.1.48 · Dec 10, 2026

- Fixed a mix-up that could show another meeting’s cover or background when switching meetings.

## 0.1.47 · Dec 10, 2026

- Nearby Ambient shows when someone nearby is using Ambient so you can ask to mute your voice.

## 0.1.46 · Dec 10, 2026

- Meeting covers now blend into the window background and tint nearby controls.

## 0.1.45 · Dec 10, 2026

- The model manager shows how much storage local models need and offers three download sizes.

## 0.1.44 · Dec 10, 2026

- Generate cover art on your Mac and describe an image aloud to create it with Speak an Image.

## 0.1.43 · Dec 10, 2026

- Live dictation updates more smoothly as Yap revises the words you’re speaking.

## 0.1.42 · Dec 10, 2026

- Turn on Type as you speak to see words appear in the active text field before you release the key.

## 0.1.41 · Dec 10, 2026

- Meetings finish processing faster, and collaborators catch up sooner when they join a session.

## 0.1.40 · Dec 9, 2026

- Reduced startup work and memory use by unloading idle speech models.

## 0.1.39 · Dec 9, 2026

- Live transcripts distinguish speakers as they talk. Ambient uses less power while listening.

## 0.1.38 · Dec 9, 2026

- Improved speaker recognition and how Ambient separates voices in conversations.

## 0.1.37 · Dec 9, 2026

- Select a person in Voice Vibes to see their individual report.

## 0.1.36 · Dec 9, 2026

- Local AI cleanup now starts while you’re still dictating to reduce the wait after you finish.

## 0.1.35 · Dec 9, 2026

- Yap includes a local language model helper for Apple Silicon.

## 0.1.34 · Dec 9, 2026

- Browse Ambient recordings by day and revisit saved moments in one place.

## 0.1.33 · Dec 9, 2026

- Ambient brings conversations, meetings and room sounds together on one timeline.

## 0.1.32 · Dec 9, 2026

- Share your Voice Vibes report as an image.

## 0.1.31 · Dec 9, 2026

- Voice Vibes introduces a Chill Score, voice profiles and seven ways to view your report.

## 0.1.30 · Dec 8, 2026

- Dictation turns more spoken numbers and expressions into written forms.

## 0.1.29 · Dec 8, 2026

- Zoom the multitrack timeline to inspect a short passage or fit the whole meeting.

## 0.1.28 · Dec 8, 2026

- Fixed a row of sound events that could take up too much space on the multitrack timeline.

## 0.1.27 · Dec 8, 2026

- Improved speaker separation in recordings with several voices and a silent system audio track.

## 0.1.26 · Dec 8, 2026

- Event Hooks can run local commands when Yap finishes tasks such as dictation or meeting transcription.

## 0.1.24 · Dec 8, 2026

- Install Yap’s local coding agent integrations from Settings.

## 0.1.23 · Dec 8, 2026

- Simplified the meeting list and made collaborative rooms easier to spot.

## 0.1.22 · Dec 8, 2026

- Improved dictation inserted in the middle of a sentence, voice commands, clipboard pasting and rejoining rooms.

## 0.1.21 · Dec 7, 2026

- Added optional always-on Ambient recording, support for longer sessions and controls for recording storage.

## 0.1.20 · Dec 7, 2026

- Improved overlapping speech in transcripts recorded with several microphones in the same room.

## 0.1.18 · Dec 7, 2026

- Automatic capture mode picks the audio source for a call or an in-person meeting.

## 0.1.17 · Dec 7, 2026

- Fixed timing drift between microphones in collaborative rooms.

## 0.1.16 · Dec 7, 2026

- Discover nearby Yap users and record a shared meeting with multiple microphones.

## 0.1.15 · Dec 7, 2026

- Choose from ten layouts for the stats header on Home.

## 0.1.14 · Dec 7, 2026

- **Native Multitrack + Scratchpad Meeting Workspace with Real Audio Waveforms:** Redesigned the Home & Meeting views in native SwiftUI with a live Notes scratchpad + transcript rail, a Today activity ribbon, and a Multitrack review timeline backed by real per-channel (`MIC` / `SYS`) RMS waveforms, `S` solo speaker filtering, scrubbing, and synchronized word-level karaoke highlighting during meeting audio playback (`audio.m4a`).
- **Resume Recording into Existing Meetings:** Resume recording directly into any completed or interrupted meeting from the review header, recovery view, or Meetings context menu — sample-aligning `mic/` and `sys/` channels across the resume boundary, preserving notes, speaker renames, and prior transcript turns, and regenerating combined playback audio on stop.
- **Pause/Mute Meeting Recording & Quick Notes Floating HUD Overlay:** Pause and resume meetings cleanly without injecting dead air, jot synced Quick Notes right from the floating meeting chip, drag the chip flush to any screen edge (fixed invisible left-side panel padding and left/right edge anchoring), and stop immediately in one click from the chip (fixing the truncated `"..."` stop button).
- **Empty Meeting Auto-Discard & Multi-Sample Speaker Profiles:** Automatically discards accidental silent meetings (`0` words & empty notes), adds speaker autocomplete + editable profiles + multi-sample voice signatures, and updates the macOS app icon to **Caret Halo**.
- **Stability & Dictation Accuracy Fixes:** Fixed a `SIGTRAP` crash in `MeetingBleedGate` when mic audio started at frame 0 or on short tail windows, prevented `YapFormatter-65M` from deleting `"I mean"` / `"you know"` on short sentences or after quoting verbs, and blocked local AI polish (`LFM2.5`) from inventing leading greetings (`"Hey, "`) or closers in chat apps.
- **213 passing Swift tests.**

## 0.1.13 · Dec 6, 2026

- **Home-integrated Meeting Notetaker & Speaker Diarization:** Record full online calls (`Online Call` dual-channel mic + CoreAudio system audio tap) or in-person discussions (`Room Mic`) directly from the **Home** tab with a live transcript, a Granola-style **Notes** scratchpad (`notes.md`), inline title & speaker renaming, transcript search, one-click Markdown/transcript copy, crash-resilient 60 s WAV chunking, and offline NVIDIA Nemotron 3 + WeSpeaker diarization.
- **Continue hands-free dictation into a Meeting Note:** When locked into hands-free dictation (`fn + Space` or double-tap `fn`), the bottom HUD pill now includes a one-click **Meeting** button that seamlessly promotes your in-progress recording into a live Meeting Note — preserving all audio already spoken, sample-aligning dual-channel capture, continuing the timer seamlessly on the floating meeting chip, and populating live transcript immediately.
- **Independent draggable Meeting Chip, global hotkey, voiceprint memory, & model setup:** Adds a separate draggable top-right `MeetingHUD` chip so hold-to-talk `fn` dictation keeps working simultaneously during meetings, a customizable global **Meeting toggle** shortcut in Settings → Hotkey, automatic cross-meeting speaker recognition via enrolled WeSpeaker voiceprints (`voiceprints.json`), and a one-click Home setup banner + background pre-download for diarization models (`yap-helper meeting-setup`).
- **Redesigned Settings → Speech Model & layout polish:** Groups speech models into **Speed & Accuracy** presets (**Instant**, **Fast & Light**, **Most Accurate**) with visual latency/accuracy metrics and live on-Mac median speed from your history, removes the redundant `Use` button on cached models, and fixes Settings & History scroll views to span the full window width.
- **Spoken `"dot"` filename snapping:** Spoken filenames like *"core ml data dot bin"* now snap cleanly to visible on-screen code/model filenames (`.bin`, `.mlmodelc`, `.wav`, `.log`, `.p8`, etc.).
- **Release & notarization docs (`RELEASING.md`) + 200 passing Swift tests.**

## 0.1.12 · Dec 6, 2026

- **Dictation accuracy & reliability overhaul:** Fixed streaming cold-start blank-output deadlocks (`LabNativeRNNT` / `LabStream`, gated by voiced-speech detection with zero no-speech hallucinations), replaced wall-clock speculative validity checks with a sample-clock `CaptureTimeline` + noise-floor-anchored quiet-speech threshold (`App` / `Recorder`), and added speculative pre-transcription during held silence for `fluid-speech-pro` and `fluid-speech-mini` (up to 15 s takes).
- **Safer text cleanup & vocabulary snapping:** Hardened `Formatter.restarts()`, `Formatter.fragments()`, `DisfluencyCleaner`, and `SentenceRepairer` against clause deletions, polarity flips, broken `"an"`/`"a"` articles, and code-switching word drops; stopped unverified screen-context distractors from overwriting everyday English words (`"start"` → `"Stuart"`, `"links"` → `"Linux"`) while keeping explicit user dictionary terms intact.
- **Opt-in local AI polish & formatting (`localPolish`):** Added a **Polish & format with local AI** toggle in Settings → Text and the menu bar (off by default) backed by the shared local `LFM2.5-1.2B` `llama-server` (`DictationRewriter`), with app-aware tone (`casual chat`, `email`, `technical`, `standard`), raw-speech formatting support, speculative pre-polish, and deterministic safety guardrails against chatbot drift, negation flips, or dropped numbers/code tokens.
- **Expanded test coverage:** 175 passing Swift tests covering speculative invariants, formatter safety, vocabulary snapping, and local AI rewrite guardrails.

## 0.1.11 · Dec 6, 2026

- **Sub-millisecond speculative streaming dictation (`parakeet-unified-streaming`):** Streams audio live via `Parakeet Unified 0.6B Streaming` with a forkable virtual-pad engine, Native Accelerate RNNT decoder, Apple Silicon AMX formatters (zero ANE contention), pre-armed `⌘V`, and speculative pre-flush during held silence so key-up → paste drops from ~350–450 ms to ~0–2 ms on normal pauses (~18 ms on tight releases).
- **Compact `fluid-speech-mini` model:** Adds Fluid Speech Mini (~253 MB ANE) as a lightweight English option alongside Fluid Speech Pro and Parakeet.
- **Audio & paste reliability upgrades (credited to FluidVoice & Handy):** Adds off-main serial `AVAudioEngine` retirement drain for faster Bluetooth A2DP recovery, `mach_absolute_time()` host-time boundary trimming, 45-tap Kaiser `vDSP` 3:1 FIR decimation, adaptive VAD release tail, and event-driven `NSPasteboardOwner` promised pasteboard receipts for reliable clipboard restoration and auto-send.
- **Local realtime clipboard-to-speech narration:** Adds menu-bar `Read Clipboard` / `Read Clipboard (Verbatim)` using `SpeechFormatter`, optional local `LFM2.5-1.2B` rewrite (`SpeechRewriter`), and Gradium `Phonon 31M` streaming playback (`Speaker`) with live HUD waveform and Esc/hotkey interruption.
- **Rich dictation timing telemetry:** Records per-take path (`speculative_hit`, `speculative_join`, `streaming`, `offline`), `keyUpMs`, `tailMs`, `asrMs`, `formatMs`, `insertMs`, `speculateMs`, `silenceAtKeyUpMs`, model, and focused app in `history.jsonl`.
- **Security, focus, updater, and reliability hardening:** Locks auto-send to the focused app/element captured at dictation end, hardens hotkey/modifier handling and Electron edit learning, improves atomic updater verification and CLI reliability, and expands tests to 164 passing cases.

## 0.1.10 · Dec 4, 2026

- **Fixed `fn` / Globe key opening the macOS Emoji Picker:** When `fn` is your dictation key, Yap now intercepts bare `fn` presses at the HID event tap and swallows them before macOS can pop up the Emoji & Symbols picker — even when no text input is focused.
- **Spoken hashtag & issue numbers + contextual screen-phrase fixes:** Spoken issue references like *"Finish hashtag 1, 2, 5, 4, 9"* now become `#12549`, and short misheard words flanked by matching on-screen words (*"Round or picker"* when *"Round org picker"* is on screen) snap cleanly to the on-screen spelling.
- **Fixed automatic learning from your edits in Electron & rich-text apps:** `EditObserver` now reads Chromium/Electron `contenteditable` fields (T3 Code, Slack, Linear, Notion, Chrome) via `AXTextMarkerRange` and child text nodes, normalizes non-breaking spaces and rendered backticks, watches for 30 s with retry, and safely learns contextual phrases + acoustic vocabulary terms even when a stop-word was misheard.
- **Lower memory footprint & smaller binary:** Stripped the release executable (`25 MB → 17 MB`), freed idle audio recording buffers and closed-window SwiftUI view trees, added `autoreleasepool` scopes around Core ML warm-up, and serialized startup model loading to avoid memory spikes.

## 0.1.9 · Dec 4, 2026

Thanks to [@nandanhere](https://github.com/nandanhere) for reporting the crash ([#2](https://github.com/xrehpicx/yap/issues/2)).

- **Fixed a crash on some Macs:** Yap could quit with a Metal error shortly after launch, usually around the first dictation, on macOS 26.6 with an M3 Pro. The formatter and YapRepair models let Core ML use the GPU, and preparing them there could abort the app. Both now run only on the Neural Engine and CPU, which is also faster: on an M4 Max, formatting takes 2.9 ms at the median instead of 7.2 ms, and 4.7 ms instead of 15.7 ms at p90.
- **Faster first dictation after launch:** both models now make one throwaway prediction while Yap starts, so the first take no longer pays for Core ML's setup. Before, that setup added up to about 1.3 s.

## 0.1.8 · Dec 1, 2026

Thanks to [@AR13570](https://github.com/AR13570) for all of this release ([#1](https://github.com/xrehpicx/yap/pull/1)), their first contribution.

- **Up to five hotkeys:** keep fn and add more keys or shortcuts alongside it, such as Right ⌥ or ⌃⌥Space. Any of them starts a dictation. Add them in Settings, where they sit on one line (click + to add, click a key to change it, hover it to remove it, and each preset chip adds or removes its key), or with `yap hotkey add <keys>` and `yap hotkey remove <keys>`.
- **Double-tap for hands-free:** double-tap the dictation key, whichever it is, to start a hands-free take. Holding fn (or another modifier hotkey) and tapping Space still works too. Tap it again, or click the pill's stop button, to finish.
- **New sounds:** a short mechanical click when a take starts and a softer one when it ends, replacing Tink and Pop. A double tap answers its second tap with a brighter click as hands-free turns on.
- **Mouse buttons as hotkeys:** the middle button and the side buttons (`middle_click`, `mouse_back`, `mouse_forward`), alone or with modifiers. They are stored in the new `extraHotkeys` config key, and existing configs keep working unchanged.

## 0.1.7 · Nov 29, 2026

- **Comprehensive spoken self-corrections (single, inline, chained, and multi-correction clips):**
  - Supports all natural spoken repair cues (`I mean`, `I meant`, `sorry`, `actually`, `wait`, `no`, `no wait`, `wait no`, `actually no`, `my bad`, `or rather`, `make it`, `scratch that`) without wiping the whole sentence when only a single slot or phrase was revised.
  - Adds inline mid-sentence parenthetical repairs (*"Can you send it to John, sorry, Sarah, before standup?"*), delayed interior slot repairs (*"Let's meet on Tuesday in the conference room. I mean Wednesday."*), `"not X"` retractions without `"I mean"` (*"Update App.swift, not App.swift, Updater.swift."*), trailing `"X, I mean."` / `"X, sorry."`, and multi-step chained or independent corrections inside a single voice clip.
  - Upgraded `YapRepair-22M` to v2 with multi-pass 3-attempt false-start collapse and equal-length 1-slot uncued revisions (*"Meet me at 5. Meet me at 6."*, *"Open the settings tab. Open the history tab."*) while keeping parallel multi-platform commands (*"Let's test it on macOS 14. Let's test it on macOS 15."*) and two-step instructions untouched.
  - Prevented `Vocabulary.unifyWithinNote` from rewriting prose verbs like `"Update"` into code filename stems like `"Updater"` (from `Updater.swift`), and prevented stray sentence breaks after dotted code filenames.

## 0.1.6 · Nov 29, 2026

- **Phrase & slot-level `"I mean …"` self-corrections:** Handles spoken mid-phrase corrections like *"Is there season three in Chainsaw Man? In I mean season two in Chainsaw Man?"* → *"Is there season two in Chainsaw Man?"*, *"Let's meet on Tuesday at 5. I mean Wednesday at 5."*, and *"Send it to John. I mean Sarah."* before filler cleanup strips `"I mean"`.

## 0.1.5 · Nov 29, 2026

- **Uncued sentence-level self-corrections (`YapRepair-22M`):** Bundled a fast (~2 ms) 22M int8 Core ML cross-encoder alongside `YapFormatter-65M` so when you start a sentence, change your mind, and immediately restate it without saying "scratch that" (e.g. *"Can you run auto update? Can you create an auto-update thing…"*), Yap cleanly drops the false start while keeping legitimate multi-step instructions untouched. Zero overhead on single-sentence dictations.

## 0.1.4 · Nov 29, 2026

- **Built-in auto-updater & update notifications:** Yap checks GitHub Releases automatically and notifies you when a new version is out via a macOS notification, a slim in-window banner, and an "Update to …" item in the menu bar. **Install & Restart** verifies both the SHA-256 checksum and Developer ID signature (same team ID) before swapping the bundle. Opt into **Install updates automatically** in Settings ▸ Updates (or `yap config set autoUpdate true`) to install silently when you've been idle for ~90 seconds so dictation is never interrupted.
- **Improved spoken self-correction handling:** Catches cross-punctuation verbatim restarts (`"Fix the crash. Fix the crash that happens when..."`), dangling abandoned clauses (`"Can you add an option to? Can you add a setting..."`), and unambiguous spoken retraction cues (`"wait, no,"`, `"no, wait,"`, `"actually, no,"`, `"never mind,"`), plus sentence-atomic neural repair decoding in `DisfluencyCleaner`.
- Aligned `yap-helper batch-eval` / `batch-transcribe` formatting order with live dictation.

## 0.1.3 · Nov 28, 2026

- An on/off switch at the top of the menu turns Yap off without quitting: the hotkey goes back to macOS, the screen is not read, and the microphone is released. The model stays loaded, so switching back on is instant. Also `yap on` and `yap off`; `yap status` and `yap doctor` show it. The setting survives restarts.
- The menu's status line lines up with the items below it.
- Text on screen no longer rewrites everyday words. With `YAP_CODESIGN_IDENTITY` in a terminal, "I don't know" came out as "IDENTITY know"; a phrase now has to be close in letters as well as sound, and contractions are read as whole words.
- A name on screen that sounds exactly like an everyday word is checked against the audio, so "cloud" can become Claude when Claude is on screen. A corrected name keeps its possessive.
- Formatting removes "like" as a filler, cut-off words ("th if" → "if"), phrases started twice ("you should you should" → "you should"), "that okay, …", a trailing "I mean" or "basically", and "So" opening a sentence. "Gonna" becomes "going to", and measurements are written in digits ("thirty-five minutes" → "35 minutes").
- FluidAudio 0.18.4.
- For contributors: `yap-helper batch-eval` runs many recordings through the app's own steps, and `scripts/eval-wispr.py` scores them against reference transcripts with and without text on screen.

## 0.1.2 · Nov 28, 2026

- Improved paragraph breaks and recognition of compound words and spoken corrections.

## 0.1.1 · Nov 28, 2026

- Added on-device formatting for longer dictations, including sentence breaks and balanced quotes.

## 0.1.0 · Nov 28, 2026

First release.

- Hold-to-talk dictation with NVIDIA Parakeet on the Neural Engine, about 50 ms from release to text.
- Pastes into the focused text field, or copies when nothing editable has focus.
- Formatting: filler words, stutters, spoken and natural lists, numbers said in pieces ("seven two seven" → 727), "new line", "new paragraph", "scratch that", spoken punctuation.
- Screen context: names and jargon visible on screen are checked against the audio and spelled right, with no added delay unless a correction is made. Identifiers such as RE-727 or python3 are matched exactly.
- Hands-free mode (hold fn, tap Space) with a stop button.
- Auto-send: press Return after pasting, per app or everywhere.
- Menu bar app with status, recent dictations, and quick settings.
- `yap` CLI: start, stop, doctor, hotkey, model, config, send, transcribe, history, logs, login item.
