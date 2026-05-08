# Clicky — Local Mode Setup

Run Clicky entirely on your machine. No API keys, no internet, no data leaving your computer.

**What runs locally:**
- **llama-server** (llama.cpp) — serves Gemma 4 on port 8080 (vision + text AI, replaces Claude)
- **whisper-server** (whisper.cpp) — speech recognition on port 2022 (replaces AssemblyAI)
- **Kokoro-FastAPI** — text-to-speech voice on port 8880 (replaces ElevenLabs)

**Minimum hardware:** Apple Silicon Mac (M1 or later), 16 GB unified memory recommended.

---

## Step 1 — Check what you already have installed

Run these commands to see what's already on your machine before installing anything.

### Check llama.cpp
```bash
# Is llama-server installed?
which llama-server

# If installed via Homebrew, check version
brew info llama.cpp
```

### Check existing Gemma 4 model files
llama.cpp uses GGUF model files. They're usually large files sitting somewhere on disk.
```bash
# Search for any GGUF files on your machine
find ~ -name "*.gguf" 2>/dev/null

# Common locations people put them
ls ~/models/ 2>/dev/null
ls ~/llama.cpp/models/ 2>/dev/null
```
If you find a file with `gemma` and `4` in the name, note the full path — you'll use it in Step 3.

### Check whisper-server
```bash
# Is it installed via Homebrew?
which whisper-server

# Check if it was built manually
ls ~/whisper.cpp/build/bin/whisper-server 2>/dev/null && echo "found" || echo "not found"

# What Whisper model files are already downloaded?
ls ~/Library/Caches/whisper/ 2>/dev/null
ls ~/whisper.cpp/models/ 2>/dev/null
```

### Check Kokoro
```bash
# Is the Python package installed?
pip3 show kokoro-fastapi 2>/dev/null

# Is Docker available as an alternative?
docker --version 2>/dev/null
```

### Check Homebrew (needed for llama.cpp and whisper.cpp)
```bash
brew --version
```
If Homebrew is not installed, get it at [brew.sh](https://brew.sh).

---

## Step 2 — Install everything

Skip any section where you already confirmed things are installed in Step 1.

### Install llama.cpp

```bash
brew install llama.cpp
```

Confirm it installed:
```bash
which llama-server
# Should print something like /opt/homebrew/bin/llama-server
```

---

### Download Gemma 4 model files

llama.cpp uses GGUF files. You need two files for Gemma 4 vision support: the main model and a multimodal projector that lets it understand images.

**Recommended: Gemma 4 12B (best screen understanding)**
```bash
# Create a folder for your models
mkdir -p ~/models

# Download the main model (~8 GB) — quantized for speed on Apple Silicon
curl -L -o ~/models/gemma-4-12b-q4_k_m.gguf \
  "https://huggingface.co/ggml-org/gemma-4-12b-GGUF/resolve/main/gemma-4-12b-q4_k_m.gguf"

# Download the vision projector (~950 MB) — required for screenshot understanding
curl -L -o ~/models/gemma-4-12b-mmproj.gguf \
  "https://huggingface.co/ggml-org/gemma-4-12b-GGUF/resolve/main/mmproj-BF16.gguf"
```

**Alternative: Gemma 4 4B (lighter, fits in 8 GB RAM, also supports audio input)**
```bash
curl -L -o ~/models/gemma-4-4b-q4_k_m.gguf \
  "https://huggingface.co/ggml-org/gemma-4-4b-GGUF/resolve/main/gemma-4-4b-q4_k_m.gguf"

curl -L -o ~/models/gemma-4-4b-mmproj.gguf \
  "https://huggingface.co/ggml-org/gemma-4-4b-GGUF/resolve/main/mmproj-BF16.gguf"
```

**Which size to pick:**
| Model | RAM needed | Best for |
|-------|-----------|----------|
| 12B | ~10 GB | Best screen understanding, reliable cursor pointing |
| 4B | ~4 GB | 8 GB machines, also handles audio input natively |

After downloading, confirm both files are present:
```bash
ls -lh ~/models/
# Should show your .gguf files with their sizes
```

---

### Install whisper-server (speech recognition)

```bash
brew install whisper-cpp
```

On first run, whisper-server downloads the model file automatically. But you can pre-download it now:
```bash
# Download the recommended model (~142 MB, fast and accurate)
whisper-cpp-download-model base.en
```

**Available model sizes:**
| Model | Size | Notes |
|-------|------|-------|
| `tiny.en` | 75 MB | Fastest, good enough for short commands |
| `base.en` | 142 MB | Recommended — fast and accurate |
| `small.en` | 466 MB | Better accuracy, slower |
| `large-v3-turbo` | 809 MB | Best accuracy |

Check what model files are already on disk:
```bash
ls ~/Library/Caches/whisper/
```

---

### Install Kokoro (text-to-speech)

```bash
pip3 install kokoro-fastapi
```

Voice model files (~300 MB) download automatically the first time Kokoro starts. You can trigger that download now:
```bash
python3 -m kokoro_fastapi --port 8880
# Wait for "Application startup complete", then Ctrl+C
```

If you prefer Docker:
```bash
docker pull ghcr.io/remsky/kokoro-fastapi-cpu:latest
```

---

## Step 3 — Start the servers

Every time you want to use Local Mode, open three terminal tabs and run one command per tab.

**Tab 1 — llama-server (Gemma 4)**

Replace the file paths with wherever your GGUF files actually are (from the `ls ~/models/` output above).
```bash
# For the 12B model
llama-server \
  --model ~/models/gemma-4-12b-q4_k_m.gguf \
  --mmproj ~/models/gemma-4-12b-mmproj.gguf \
  --port 8080 \
  --n-gpu-layers 99

# For the 4B model
llama-server \
  --model ~/models/gemma-4-4b-q4_k_m.gguf \
  --mmproj ~/models/gemma-4-4b-mmproj.gguf \
  --port 8080 \
  --n-gpu-layers 99
```
`--n-gpu-layers 99` offloads the entire model to your GPU (Metal on Apple Silicon) for maximum speed.

Wait until you see: `llama server listening`

**Tab 2 — whisper-server**
```bash
whisper-server --model base.en --port 2022
```
Wait until you see: `whisper server listening`

**Tab 3 — Kokoro**
```bash
python3 -m kokoro_fastapi --port 8880
# or with Docker:
# docker run -p 8880:8880 ghcr.io/remsky/kokoro-fastapi-cpu:latest
```
Wait until you see: `Application startup complete`

---

### Verify all three are up

```bash
# llama-server — should return JSON listing available models
curl http://localhost:8080/v1/models

# whisper-server — should respond (not "connection refused")
curl http://localhost:2022/

# Kokoro — should return a list of voices
curl http://localhost:8880/v1/voices
```

All three should respond before you switch on Local Mode in Clicky.

---

## Step 4 — Enable Local Mode in Clicky

1. Click the Clicky icon in your menu bar
2. Find the **Local Mode** toggle — it shows the current backend underneath (`Claude · AssemblyAI · ElevenLabs`)
3. Flip it on — it switches to `llama.cpp · Whisper · Kokoro`
4. Hold `Control+Option` and ask something

---

## Managing model files

```bash
# See all GGUF model files and their sizes
find ~ -name "*.gguf" -exec ls -lh {} \;

# See Whisper model files
ls -lh ~/Library/Caches/whisper/

# Free up space by deleting a model you no longer use
rm ~/models/gemma-4-4b-q4_k_m.gguf
rm ~/models/gemma-4-4b-mmproj.gguf
```

To download a newer version of Gemma 4 in the future, re-run the `curl` commands from Step 2 with updated filenames from [huggingface.co/ggml-org](https://huggingface.co/ggml-org).

---

## Troubleshooting

**"Connection refused" when using Local Mode**
One of the three servers isn't running. Run the verify commands above to find which one, then start it.

**llama-server crashes on startup**
The model file may be corrupted or the wrong format. Re-download it. Also confirm both the main model and the `mmproj` file are present — llama-server needs both for vision.

**Whisper returns empty transcripts**
Try a larger model: replace `base.en` with `small.en`. Also check the whisper-server terminal for errors.

**Gemma 4 is very slow**
Confirm Metal GPU offload is working:
```bash
# While llama-server is running with --n-gpu-layers 99, watch the output
# It should say something like "offloaded XX/XX layers to GPU"
```
If it shows 0 layers on GPU, your model may be too large for your RAM — switch to the 4B model.

**Kokoro produces no audio**
On first run it downloads voice files. Check the Kokoro terminal and wait for the download to finish before using Local Mode.

**whisper-cpp-download-model command not found**
```bash
# Try the full path
/opt/homebrew/bin/whisper-cpp-download-model base.en
# or trigger the download by just starting the server once:
whisper-server --model base.en --port 2022
```
