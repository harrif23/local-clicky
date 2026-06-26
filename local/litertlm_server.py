"""
LiteRT-LM server — Gemma 4 multimodal (text + image + audio) for Clicky.

Replaces BOTH the old whisper-server (speech-to-text) and llama-server (vision
LLM) with a single Gemma 4 E2B model that natively understands the user's voice,
their screenshots, and text in one forward pass. The user's spoken audio goes
straight into the model — there is no separate transcription step.

  push-to-talk audio + screenshot(s)  ->  Gemma 4 (litert-lm)  ->  streamed text

Runs on port 8080 to match what LiteRTLMClient.swift expects. TTS is still done
separately by the Kokoro server on :8880.

Endpoints (OpenAI-ish, but purpose-built):
  GET  /health    -> {"status": "ok"}
  POST /respond   -> Server-Sent Events stream of response text tokens.
        body: {
          "system_prompt": str (optional; (re)creates the conversation when it
                                 differs from the current one or reset=true),
          "audio_b64":     str (optional; base64 WAV, 16 kHz mono PCM16),
          "images":        [str] (optional; base64 JPEG/PNG screenshots),
          "text":          str (optional; extra text instruction),
          "reset":         bool (optional; start a fresh conversation)
        }
        SSE: a series of `data: <token>` lines, terminated by `data: [DONE]`.

Start:
    source local/venv/bin/activate
    python local/litertlm_server.py
"""

import argparse
import base64
import contextlib
import json
import os
import sys
import threading
import time
from pathlib import Path

# litert-lm prints a lot of init logging to stderr on import — silence it.
_devnull = open(os.devnull, "w")
_saved_stderr = os.dup(sys.stderr.fileno())
os.dup2(_devnull.fileno(), sys.stderr.fileno())
import litert_lm  # noqa: E402
os.dup2(_saved_stderr, sys.stderr.fileno())
os.close(_saved_stderr)
_devnull.close()

import uvicorn
from fastapi import FastAPI, Request
from fastapi.responses import JSONResponse, StreamingResponse

DEFAULT_MODEL_PATH = Path.home() / "models" / "gemma4-e2b" / "gemma-4-E2B-it.litertlm"

# A minimal fallback used only if the app never sends a system prompt.
FALLBACK_SYSTEM_PROMPT = "you're a friendly voice companion. keep replies short and spoken-style."


@contextlib.contextmanager
def _suppress_stderr():
    """litert-lm logs verbosely to stderr during inference; keep our logs clean."""
    devnull = open(os.devnull, "w")
    saved = os.dup(sys.stderr.fileno())
    os.dup2(devnull.fileno(), sys.stderr.fileno())
    try:
        yield
    finally:
        os.dup2(saved, sys.stderr.fileno())
        os.close(saved)
        devnull.close()


class GemmaMultimodalEngine:
    """Owns the litert-lm engine and the single ongoing conversation.

    The app is single-user, so we keep one conversation and serialize requests
    with a lock (the engine is not safe to call concurrently). The conversation
    retains history across turns; passing a new system prompt or reset=true
    rebuilds it from scratch.
    """

    def __init__(self, model_path: str):
        self._model_path = model_path
        self._lock = threading.Lock()
        self._current_system_prompt: str | None = None
        self._conversation = None
        self._turn_count = 0

        print(f"Loading Gemma 4 multimodal model from {model_path} ...", flush=True)
        with _suppress_stderr():
            # Run token generation on the GPU (Metal on Apple Silicon). Decode —
            # the token-by-token step you feel as lag — is what the GPU
            # accelerates most, and offloading it also eases memory pressure on
            # 16 GB machines where CPU inference competes for RAM.
            #
            # Backends are passed as instances (Backend.GPU()) to match the
            # LiteRT-LM docs. Vision runs on the GPU too, but audio stays on the
            # CPU: the documented multimodal example only ever puts vision on the
            # GPU and keeps audio on the CPU, and putting audio on the GPU fails
            # to create the engine for this Gemma 4 build.
            self._engine = litert_lm.Engine(
                model_path,
                backend=litert_lm.Backend.GPU(),
                audio_backend=litert_lm.Backend.CPU(),
                vision_backend=litert_lm.Backend.GPU(),
            )
            self._engine.__enter__()
        print("Gemma 4 ready.", flush=True)

    def _rebuild_conversation(self, system_prompt: str) -> None:
        if self._conversation is not None:
            with contextlib.suppress(Exception):
                self._conversation.__exit__(None, None, None)
        with _suppress_stderr():
            self._conversation = self._engine.create_conversation(
                messages=[{"role": "system", "content": system_prompt}]
            )
            self._conversation.__enter__()
        self._current_system_prompt = system_prompt

    def stream_response(self, system_prompt, audio_b64, images, text, reset):
        """Yields response text tokens for one turn. Caller must consume fully.

        The engine handles one turn at a time, so we serialize with a lock. We
        acquire it with a timeout and always release it in `finally` — so a
        client that disconnects mid-stream (e.g. the app cancels a turn when the
        user speaks again) can't leave the lock held and wedge every later
        request.

        A new turn WAITS in line for the previous one rather than erroring out:
        when the user re-presses, the app drops the old HTTP connection, the old
        generation aborts at its next token and releases the lock, and this
        waiting request then proceeds. The long timeout is only a last-resort
        backstop against a genuinely stuck generation.
        """
        acquired = self._lock.acquire(timeout=2)
        if not acquired:
            yield {"__error__": "model is busy with another request"}
            return

        try:
            self._turn_count += 1
            turn_number = self._turn_count
            effective_prompt = system_prompt or self._current_system_prompt or FALLBACK_SYSTEM_PROMPT
            needs_rebuild = (
                self._conversation is None
                or reset
                or (system_prompt is not None and system_prompt != self._current_system_prompt)
            )
            if needs_rebuild:
                self._rebuild_conversation(effective_prompt)

            # One concise line per turn so the terminal shows that a request
            # arrived and what it contained (without unsilencing litert-lm's noise).
            text_preview = (text or "").replace("\n", " ")
            if len(text_preview) > 60:
                text_preview = text_preview[:57] + "..."
            print(
                f"→ turn {turn_number}: {len(images)} img, "
                f"audio={'yes' if audio_b64 else 'no'}, "
                f"text={text_preview!r}"
                + (" [rebuilt conversation]" if needs_rebuild else ""),
                flush=True,
            )

            # Build the multimodal user message: screenshots first, then the
            # spoken audio, then any text instruction. Gemma sees the screen,
            # hears the user, and reads the instruction together.
            content = []
            for image_b64 in images:
                content.append({"type": "image", "blob": image_b64})
            if audio_b64:
                content.append({"type": "audio", "blob": audio_b64})
            if text:
                content.append({"type": "text", "text": text})
            if not content:
                content.append({"type": "text", "text": "respond to the user."})

            generation_start_time = time.monotonic()
            time_to_first_token = None
            token_count = 0
            with _suppress_stderr():
                for chunk in self._conversation.send_message_async(
                    {"role": "user", "content": content}
                ):
                    if not isinstance(chunk, dict):
                        continue
                    for content_item in chunk.get("content", []):
                        token = content_item.get("text", "")
                        if token:
                            if time_to_first_token is None:
                                time_to_first_token = time.monotonic() - generation_start_time
                            token_count += 1
                            yield token

            total_elapsed = time.monotonic() - generation_start_time
            print(
                f"← turn {turn_number}: {token_count} tokens, "
                f"first token {time_to_first_token or total_elapsed:.2f}s, "
                f"total {total_elapsed:.2f}s",
                flush=True,
            )
        finally:
            self._lock.release()


app = FastAPI()
engine: GemmaMultimodalEngine | None = None


@app.get("/health")
def health():
    return {"status": "ok"}


@app.post("/respond")
async def respond(request: Request):
    body = await request.json()
    system_prompt = body.get("system_prompt")
    audio_b64 = body.get("audio_b64")
    images = body.get("images") or []
    text = body.get("text")
    reset = bool(body.get("reset", False))

    if engine is None:
        return JSONResponse({"error": "engine not loaded"}, status_code=503)

    def event_stream():
        try:
            for token in engine.stream_response(system_prompt, audio_b64, images, text, reset):
                # SSE frame. JSON-encode the token so newlines/quotes survive.
                yield f"data: {json.dumps(token)}\n\n"
        except Exception as error:  # surface failures to the client instead of hanging
            yield f"data: {json.dumps({'__error__': str(error)})}\n\n"
        finally:
            yield "data: [DONE]\n\n"

    return StreamingResponse(event_stream(), media_type="text/event-stream")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--model", type=Path, default=DEFAULT_MODEL_PATH)
    parser.add_argument("--host", type=str, default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8080)
    args = parser.parse_args()

    global engine
    engine = GemmaMultimodalEngine(str(args.model))

    uvicorn.run(app, host=args.host, port=args.port, log_level="warning")


if __name__ == "__main__":
    main()
