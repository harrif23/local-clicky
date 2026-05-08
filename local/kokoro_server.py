"""
Kokoro TTS server — OpenAI-compatible /v1/audio/speech endpoint.

Uses kokoro-onnx with the locally downloaded ONNX model files.
Runs on port 8880 to match what LocalKokoroTTSClient.swift expects.

Start:
    source local/venv/bin/activate
    python local/kokoro_server.py

Available voices:
    af_heart    American female, warm (default)
    af_bella    American female
    af_sarah    American female, clear
    af_nicole   American female
    am_adam     American male
    am_michael  American male
    bf_emma     British female
    bm_george   British male
"""

import io
import os
from pathlib import Path

import numpy as np
import soundfile as sf
import uvicorn
from fastapi import FastAPI, HTTPException
from fastapi.responses import Response
from pydantic import BaseModel
from kokoro_onnx import Kokoro

# ── Model paths ───────────────────────────────────────────────────────────────

KOKORO_MODEL_PATH  = Path.home() / "models" / "kokoro" / "kokoro-v1.0.int8.onnx"
KOKORO_VOICES_PATH = Path.home() / "models" / "kokoro" / "voices-v1.0.bin"

# ── Load model once at startup ─────────────────────────────────────────────────

print(f"Loading Kokoro model from {KOKORO_MODEL_PATH} ...")
kokoro = Kokoro(str(KOKORO_MODEL_PATH), str(KOKORO_VOICES_PATH))
print("Kokoro ready.")

# ── FastAPI app ────────────────────────────────────────────────────────────────

app = FastAPI(title="Kokoro TTS Server")


class SpeechRequest(BaseModel):
    model: str = "kokoro"
    input: str
    voice: str = "af_heart"
    response_format: str = "wav"
    speed: float = 1.0


@app.get("/health")
def health():
    return {"status": "ok"}


@app.get("/v1/voices")
def list_voices():
    return {
        "voices": [
            "af_heart", "af_bella", "af_sarah", "af_nicole",
            "am_adam", "am_michael",
            "bf_emma", "bm_george"
        ]
    }


@app.post("/v1/audio/speech")
def create_speech(request: SpeechRequest):
    if not request.input or not request.input.strip():
        raise HTTPException(status_code=400, detail="input text is required")

    try:
        samples, sample_rate = kokoro.create(
            request.input.strip(),
            voice=request.voice,
            speed=request.speed,
            lang="en-us"
        )
    except Exception as error:
        raise HTTPException(status_code=500, detail=f"Kokoro synthesis failed: {error}")

    # Convert numpy float32 samples to WAV bytes in memory
    samples = np.clip(samples.astype(np.float32), -1.0, 1.0)
    buffer = io.BytesIO()
    sf.write(buffer, samples, sample_rate, format="WAV", subtype="PCM_16")
    wav_bytes = buffer.getvalue()

    return Response(
        content=wav_bytes,
        media_type="audio/wav",
        headers={"Content-Disposition": "attachment; filename=speech.wav"}
    )


# ── Entry point ────────────────────────────────────────────────────────────────

if __name__ == "__main__":
    uvicorn.run(app, host="127.0.0.1", port=8880)
