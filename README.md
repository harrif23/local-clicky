Update: April 27, 2026.

Hi there! I'm Farza, the guy that made Clicky.

The existing codebase remains open source. Tinker with it, make it yours, start a company out of it, do whatever you want I don't mind. But, for all the new stuff I'm hacking on, gonna keep it private. To get the latest Clicky, you can go [here](https://www.heyclicky.com/).

I also tweeted about this [here](https://x.com/FarzaTV/status/2043402737828962489).

Go crazy with this repo!! It's an MIT license.

# Hi, this is Clicky.
It's an AI teacher that lives as a buddy next to your cursor. It can see your screen, talk to you, and even point at stuff. Kinda like having a real teacher next to you.

Download it [here](https://www.clicky.so/) for free.

Here's the [original tweet](https://x.com/FarzaTV/status/2041314633978659092) that kinda blew up for a demo for more context.

![Clicky — an ai buddy that lives on your mac](clicky-demo.gif)

This is the open-source version of Clicky for those that want to hack on it, build their own features, or just see how it works under the hood.

> **This fork is fully local.** All cloud APIs (Anthropic, AssemblyAI, ElevenLabs) and the Cloudflare Worker have been removed. Clicky now runs entirely on-device against a local Gemma 4 multimodal model and a local Kokoro TTS server. Nothing leaves your machine.

## Setup

Full step-by-step instructions live in [`LOCAL_SETUP.md`](LOCAL_SETUP.md). The short version:

### Prerequisites

- macOS 14.2+ (for ScreenCaptureKit), Apple Silicon recommended
- Xcode 15+
- Python 3.10+ (for the two local model servers)
- Models under `~/models/`:
  - `gemma4-e2b/gemma-4-E2B-it.litertlm` (Gemma 4 E2B for LiteRT-LM)
  - `kokoro/kokoro-v1.0.int8.onnx` + `kokoro/voices-v1.0.bin` (Kokoro TTS)

### 1. Start the local servers

```bash
cd local
python3 -m venv venv
./venv/bin/pip install litert-lm fastapi uvicorn kokoro-onnx soundfile

./start_litertlm.sh   # Gemma 4 multimodal on :8080
./start_kokoro.sh     # Kokoro TTS on :8880
```

Check both: `curl -s http://127.0.0.1:8080/health` and `:8880/health` should return `{"status":"ok"}`.

### 2. Open in Xcode and run

```bash
open leanring-buddy.xcodeproj
```

1. Select the `leanring-buddy` scheme (the typo is intentional, long story)
2. Set your signing team under Signing & Capabilities
3. Hit **Cmd + R** to build and run

The app appears in your menu bar (not the dock). Click the icon, grant permissions, hold **Control + Option** and talk.

### Permissions the app needs

- **Microphone** — for push-to-talk voice capture
- **Accessibility** — for the global keyboard shortcut (Control + Option)
- **Screen Recording** + **Screen Content** — for screenshots via ScreenCaptureKit

## Architecture

Full breakdown in [`AGENTS.md`](AGENTS.md) (a.k.a. `CLAUDE.md`). Short version:

**Menu bar app** (no dock icon) with two `NSPanel` windows — the control panel dropdown and a full-screen transparent cursor overlay. Push-to-talk records your voice and sends the audio + a screenshot straight to a local **Gemma 4** model (served by LiteRT-LM) — Gemma hears the voice, sees the screen, and streams the reply in one pass (no separate transcription). The reply is spoken sentence-by-sentence through a local **Kokoro** TTS server. Gemma embeds `[POINT:x,y:label:screenN]` tags to make the cursor fly to specific UI elements across multiple monitors.

## Project structure

```
leanring-buddy/             # Swift source (yes, the typo stays)
  CompanionManager.swift       # Central state machine
  CompanionPanelView.swift     # Menu bar panel UI
  LiteRTLMClient.swift         # Streams voice+image → Gemma over SSE
  LiteRTLMAudioCaptureProvider.swift  # Captures push-to-talk audio (no STT)
  LocalKokoroTTSClient.swift   # Local sentence-streaming TTS
  OverlayWindow.swift          # Blue cursor overlay
  BuddyDictation*.swift        # Push-to-talk pipeline
local/                      # Local model servers (Python)
  litertlm_server.py           # Gemma 4 multimodal — /respond (SSE)
  kokoro_server.py             # Kokoro TTS — /v1/audio/speech
  start_litertlm.sh, start_kokoro.sh
AGENTS.md                   # Full architecture doc (agents read this)
LOCAL_SETUP.md              # Local setup guide
```

## Contributing

PRs welcome. If you're using Claude Code, it already knows the codebase — just tell it what you want to build and point it at `CLAUDE.md`.

Got feedback? DM me on X [@farzatv](https://x.com/farzatv).
