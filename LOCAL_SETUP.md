# Clicky — Local Mode Setup

Run Clicky entirely on your machine. No API keys, no internet, no data leaving your computer.

Local mode uses **two** servers (down from three — Whisper and llama.cpp are gone):

- **LiteRT-LM (Gemma 4 E2B)** — port `8080`. One multimodal model that hears the
  user's voice, sees their screenshots, and generates the reply. This single model
  replaces both the old speech-to-text (Whisper) and vision LLM (llama.cpp) steps —
  the recorded push-to-talk audio goes straight into Gemma, no transcription.
- **Kokoro-FastAPI** — port `8880`. Text-to-speech for Clicky's spoken replies.

**Minimum hardware:** Apple Silicon Mac (M1 or later). With only two models loaded
(instead of three) local mode fits more comfortably in 16 GB.

---

## Step 1 — Models

Both servers expect their models under `~/models/`:

```bash
# Gemma 4 E2B for LiteRT-LM (text + image + audio)
ls ~/models/gemma4-e2b/gemma-4-E2B-it.litertlm

# Kokoro TTS
ls ~/models/kokoro/kokoro-v1.0.int8.onnx ~/models/kokoro/voices-v1.0.bin
```

The `.litertlm` Gemma 4 model is published by Google on Hugging Face
(`google-ai-edge` / LiteRT community). Download it with `huggingface-cli` and place
it at `~/models/gemma4-e2b/gemma-4-E2B-it.litertlm`. The first run also generates
`*.xnnpack_cache` files next to it (text, audio encoder, audio adapter) — keep them;
they make subsequent loads fast.

Kokoro model files:
```bash
mkdir -p ~/models/kokoro && cd ~/models/kokoro
curl -LO https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/kokoro-v1.0.int8.onnx
curl -LO https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/voices-v1.0.bin
```

---

## Step 2 — Python environment

Both servers run from a single virtualenv in `local/venv`:

```bash
cd local
python3 -m venv venv
./venv/bin/pip install --upgrade pip
./venv/bin/pip install litert-lm fastapi uvicorn kokoro-onnx soundfile
```

`litert-lm` (PyPI package `litert-lm`) bundles the LiteRT runtime and the Gemma
multimodal engine — no separate llama.cpp or whisper.cpp build required.

---

## Step 3 — Start the servers

Two terminals (or run them in the background):

```bash
# Terminal 1 — Gemma 4 multimodal on :8080
cd local && ./start_litertlm.sh

# Terminal 2 — Kokoro TTS on :8880
cd local && ./start_kokoro.sh
```

Verify both are up:
```bash
curl -s http://127.0.0.1:8080/health   # -> {"status":"ok"}
curl -s http://127.0.0.1:8880/health   # -> {"status":"ok"}
```

The Gemma server loads the model once at startup (a few seconds) and keeps an
ongoing conversation in memory across turns.

---

## Step 4 — Enable Local Mode in the app

Open the Clicky menu-bar panel and turn on **Local Mode**. The subtitle should read
**“Gemma 4 (LiteRT-LM) · Kokoro”**. Hold **ctrl + option** and speak — your voice and
a screenshot of your screen(s) go straight to Gemma, and the reply is streamed back
sentence-by-sentence through Kokoro.

---

## How it works

```
push-to-talk audio  ┐
screenshot(s)       ┼─►  LiteRT-LM (Gemma 4, :8080)  ──►  streamed text
                    ┘                                          │
                                          sentence-by-sentence ▼
                                                  Kokoro TTS (:8880)  ──►  speaker
```

- The app records your voice as 16 kHz mono WAV and sends it as a base64 blob — Gemma
  transcribes-and-understands in one pass, so there is no separate STT latency.
- Each finished sentence is spoken via Kokoro while Gemma is still generating the
  next one, minimizing time-to-first-audio.
- `[POINT:x,y:label:screenN]` tags in Gemma's reply drive the blue cursor overlay,
  exactly as in cloud mode.

## Troubleshooting

- **`curl :8080/health` fails** — the Gemma server didn't start. Check the terminal
  for a missing-model or missing-dependency error; confirm Step 1 and Step 2.
- **Slow first response** — the very first turn after launch warms caches; later turns
  are faster. Running fewer other apps frees memory on 16 GB machines.
- **No voice output** — confirm the Kokoro server is healthy on :8880.
