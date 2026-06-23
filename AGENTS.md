# Clicky - Agent Instructions

<!-- This is the single source of truth for all AI coding agents. CLAUDE.md is a symlink to this file. -->
<!-- AGENTS.md spec: https://github.com/agentsmd/agents.md — supported by Claude Code, Cursor, Copilot, Gemini CLI, and others. -->

## Overview

macOS menu bar companion app. Lives entirely in the macOS status bar (no dock icon, no main window). Clicking the menu bar icon opens a custom floating panel with companion voice controls. Uses push-to-talk (ctrl+option) to capture voice input and sends the recorded audio + a screenshot of the user's screen straight to a **local Gemma 4 multimodal model**. Gemma responds with text (streamed), which is spoken aloud via a local Kokoro TTS server. A blue cursor overlay can fly to and point at UI elements Gemma references on any connected monitor.

**Clicky is fully local — there are no cloud API connections.** Everything runs on-device against two local servers (Gemma via LiteRT-LM, Kokoro for TTS). Nothing leaves the machine.

## Architecture

- **App Type**: Menu bar-only (`LSUIElement=true`), no dock icon or main window
- **Framework**: SwiftUI (macOS native) with AppKit bridging for menu bar panel and cursor overlay
- **Pattern**: MVVM with `@StateObject` / `@Published` state management
- **AI (voice + vision + text)**: Gemma 4 E2B served by **LiteRT-LM** (`local/litertlm_server.py`, port `8080`). One on-device multimodal model that hears the user's voice, sees their screenshots, and streams the reply — replacing the old cloud STT (AssemblyAI) and chat LLM (Claude) entirely. There is no transcription step.
- **Text-to-Speech**: **Kokoro** (`local/kokoro_server.py`, port `8880`), local, OpenAI-compatible.
- **Screen Capture**: ScreenCaptureKit (macOS 14.2+), multi-monitor support, capped at 1280px long edge.
- **Voice Input**: Push-to-talk via `AVAudioEngine`; the captured audio (16 kHz mono WAV) is sent as-is to Gemma. System-wide keyboard shortcut via listen-only CGEvent tap.
- **Element Pointing**: Gemma embeds `[POINT:x,y:label:screenN]` tags in responses. The overlay parses these, maps coordinates to the correct monitor, and animates the blue cursor along a bezier arc to the target.
- **Concurrency**: `@MainActor` isolation, async/await throughout
- **Analytics**: none (no telemetry; nothing is sent off-device)

### Key Architecture Decisions

**Menu Bar Panel Pattern**: The companion panel uses `NSStatusItem` for the menu bar icon and a custom borderless `NSPanel` for the floating control panel. This gives full control over appearance (dark, rounded corners, custom shadow) and avoids the standard macOS menu/popover chrome. The panel is non-activating so it doesn't steal focus. A global event monitor auto-dismisses it on outside clicks.

**Cursor Overlay**: A full-screen transparent `NSPanel` hosts the blue cursor companion. It's non-activating, joins all Spaces, and never steals focus. The cursor position, response text, waveform, and pointing animations all render in this overlay via SwiftUI through `NSHostingView`.

**Global Push-To-Talk Shortcut**: Background push-to-talk uses a listen-only `CGEvent` tap instead of an AppKit global monitor so modifier-based shortcuts like `ctrl + option` are detected more reliably while the app is running in the background.

**Transient Cursor Mode**: When "Show Clicky" is off, pressing the hotkey fades in the cursor overlay for the duration of the interaction (recording → response → TTS → optional pointing), then fades it out automatically after 1 second of inactivity.

**Local-only (Gemma 4 multimodal via LiteRT-LM)**: Clicky runs entirely on-device — there are no cloud API connections, no proxy, no telemetry. A single **Gemma 4 E2B** model served by **LiteRT-LM** (`local/litertlm_server.py`, port `8080`) does speech understanding + vision + chat in one pass: the user's recorded push-to-talk audio (base64 WAV) and screenshot(s) are sent straight to Gemma, which hears the voice, sees the screen, and streams the reply — there is no separate transcription step. `LiteRTLMAudioCaptureProvider` reuses the dictation/audio-capture pipeline but, instead of transcribing, hands back the recorded WAV; `CompanionManager.sendAudioToGemmaWithScreenshot` forwards it to the server via `LiteRTLMClient` (SSE streaming). Conversation history is kept server-side by LiteRT-LM (the app sends `reset` on the first turn after launch). TTS is **Kokoro** (`local/kokoro_server.py`, port `8880`).

**Streaming Sentence TTS**: `CompanionManager` does not wait for the full Gemma response before speaking. `IncrementalSentenceExtractor` pulls complete sentences out of the streaming response as they finish (excluding the trailing `[POINT:...]` tag, which lives past the first `[`), and feeds each to `LocalKokoroTTSClient.enqueueSpeechChunk`. Sentence N's audio synthesizes while the model is still generating sentence N+1, and the Kokoro client plays chunks back-to-back via an internal `AVAudioPlayerDelegate` queue. This overlaps the LLM and TTS stages instead of summing them, cutting time-to-first-audio. Local clients connect to `127.0.0.1` (not `localhost`) to avoid the IPv6 `::1` connect-then-retry penalty.

## Key Files

| File | Lines | Purpose |
|------|-------|---------|
| `leanring_buddyApp.swift` | ~89 | Menu bar app entry point. Uses `@NSApplicationDelegateAdaptor` with `CompanionAppDelegate` which creates `MenuBarPanelManager` and starts `CompanionManager`. No main window — the app lives entirely in the status bar. |
| `CompanionManager.swift` | ~990 | Central state machine. Owns dictation, shortcut monitoring, screen capture, the Gemma client, Kokoro TTS, and overlay management. Tracks voice state (idle/listening/processing/responding) and cursor visibility. Coordinates the full push-to-talk → screenshot → Gemma → streaming TTS → pointing pipeline. |
| `MenuBarPanelManager.swift` | ~243 | NSStatusItem + custom NSPanel lifecycle. Creates the menu bar icon, manages the floating companion panel (show/hide/position), installs click-outside-to-dismiss monitor. |
| `CompanionPanelView.swift` | ~705 | SwiftUI panel content for the menu bar dropdown. Shows companion status, push-to-talk instructions, a local-backend status row, permissions UI, DM feedback button, and quit button. Dark aesthetic using `DS` design system. |
| `OverlayWindow.swift` | ~881 | Full-screen transparent overlay hosting the blue cursor, response text, waveform, and spinner. Handles cursor animation, element pointing with bezier arcs, multi-monitor coordinate mapping, and fade-out transitions. |
| `CompanionResponseOverlay.swift` | ~217 | SwiftUI view for the response text bubble and waveform displayed next to the cursor in the overlay. |
| `CompanionScreenCaptureUtility.swift` | ~132 | Multi-monitor screenshot capture using ScreenCaptureKit. Returns labeled image data for each connected display. |
| `BuddyDictationManager.swift` | ~866 | Push-to-talk voice pipeline. Handles microphone capture via `AVAudioEngine`, provider-aware permission checks, keyboard/button dictation sessions, transcript finalization, shortcut parsing, contextual keyterms, and live audio-level reporting for waveform feedback. |
| `BuddyTranscriptionProvider.swift` | ~40 | Protocol surface for voice capture + a factory that always returns the local Gemma voice-capture provider. |
| `LiteRTLMClient.swift` | ~160 | Client for the local LiteRT-LM Gemma server. POSTs recorded audio (WAV) + screenshots + system prompt to `/respond` and streams the reply over SSE. Replaces the old Claude client. |
| `LiteRTLMAudioCaptureProvider.swift` | ~120 | `BuddyTranscriptionProvider` that doesn't transcribe — it buffers push-to-talk PCM16 and, on release, hands back the recorded audio as a base64 WAV (delivered on the main queue). Replaces the Whisper/AssemblyAI providers. |
| `LocalKokoroTTSClient.swift` | ~175 | Local Kokoro TTS client. Streams per-sentence audio chunks and plays them back-to-back via an `AVAudioPlayerDelegate` queue. The only TTS backend. |
| `BuddyAudioConversionSupport.swift` | ~108 | Audio conversion helpers. Converts live mic buffers to PCM16 mono audio and builds WAV payloads. |
| `GlobalPushToTalkShortcutMonitor.swift` | ~132 | System-wide push-to-talk monitor. Owns the listen-only `CGEvent` tap and publishes press/release transitions. |
| `DesignSystem.swift` | ~880 | Design system tokens — colors, corner radii, shared styles. All UI references `DS.Colors`, `DS.CornerRadius`, etc. |
| `WindowPositionManager.swift` | ~262 | Window placement logic, Screen Recording permission flow, and accessibility permission helpers. |
| `local/litertlm_server.py` | ~190 | Python LiteRT-LM server. Loads Gemma 4 E2B once (vision + audio backends), exposes `GET /health` and SSE `POST /respond` for voice + image + text → streamed tokens. |
| `local/kokoro_server.py` | ~105 | Python Kokoro TTS server (OpenAI-compatible `/v1/audio/speech`). |

## Build & Run

```bash
# Open in Xcode
open leanring-buddy.xcodeproj

# Select the leanring-buddy scheme, set signing team, Cmd+R to build and run

# Known non-blocking warnings: Swift 6 concurrency warnings,
# deprecated onChange warning in OverlayWindow.swift. Do NOT attempt to fix these.
```

**Do NOT run `xcodebuild` from the terminal** — it invalidates TCC (Transparency, Consent, and Control) permissions and the app will need to re-request screen recording, accessibility, etc.

## Local servers

The app talks to two local servers (no cloud). See `LOCAL_SETUP.md` for full setup.

```bash
cd local
python3 -m venv venv
./venv/bin/pip install litert-lm fastapi uvicorn kokoro-onnx soundfile

# Terminal 1 — Gemma 4 multimodal on :8080
./start_litertlm.sh
# Terminal 2 — Kokoro TTS on :8880
./start_kokoro.sh
```

Models live under `~/models/` (`gemma4-e2b/gemma-4-E2B-it.litertlm`, `kokoro/`).

## Code Style & Conventions

### Variable and Method Naming

IMPORTANT: Follow these naming rules strictly. Clarity is the top priority.

- Be as clear and specific with variable and method names as possible
- **Optimize for clarity over concision.** A developer with zero context on the codebase should immediately understand what a variable or method does just from reading its name
- Use longer names when it improves clarity. Do NOT use single-character variable names
- Example: use `originalQuestionLastAnsweredDate` instead of `originalAnswered`
- When passing props or arguments to functions, keep the same names as the original variable. Do not shorten or abbreviate parameter names. If you have `currentCardData`, pass it as `currentCardData`, not `card` or `cardData`

### Code Clarity

- **Clear is better than clever.** Do not write functionality in fewer lines if it makes the code harder to understand
- Write more lines of code if additional lines improve readability and comprehension
- Make things so clear that someone with zero context would completely understand the variable names, method names, what things do, and why they exist
- When a variable or method name alone cannot fully explain something, add a comment explaining what is happening and why

### Swift/SwiftUI Conventions

- Use SwiftUI for all UI unless a feature is only supported in AppKit (e.g., `NSPanel` for floating windows)
- All UI state updates must be on `@MainActor`
- Use async/await for all asynchronous operations
- Comments should explain "why" not just "what", especially for non-obvious AppKit bridging
- AppKit `NSPanel`/`NSWindow` bridged into SwiftUI via `NSHostingView`
- All buttons must show a pointer cursor on hover
- For any interactive element, explicitly think through its hover behavior (cursor, visual feedback, and whether hover should communicate clickability)

### Do NOT

- Do not add features, refactor code, or make "improvements" beyond what was asked
- Do not add docstrings, comments, or type annotations to code you did not change
- Do not try to fix the known non-blocking warnings (Swift 6 concurrency, deprecated onChange)
- Do not rename the project directory or scheme (the "leanring" typo is intentional/legacy)
- Do not run `xcodebuild` from the terminal — it invalidates TCC permissions

## Git Workflow

- Branch naming: `feature/description` or `fix/description`
- Commit messages: imperative mood, concise, explain the "why" not the "what"
- Do not force-push to main

## Self-Update Instructions

<!-- AI agents: follow these instructions to keep this file accurate. -->

When you make changes to this project that affect the information in this file, update this file to reflect those changes. Specifically:

1. **New files**: Add new source files to the "Key Files" table with their purpose and approximate line count
2. **Deleted files**: Remove entries for files that no longer exist
3. **Architecture changes**: Update the architecture section if you introduce new patterns, frameworks, or significant structural changes
4. **Build changes**: Update build commands if the build process changes
5. **New conventions**: If the user establishes a new coding convention during a session, add it to the appropriate conventions section
6. **Line count drift**: If a file's line count changes significantly (>50 lines), update the approximate count in the Key Files table

Do NOT update this file for minor edits, bug fixes, or changes that don't affect the documented architecture or conventions.
