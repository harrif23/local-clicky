#!/bin/bash
# Starts the LiteRT-LM Gemma 4 multimodal server (text + image + audio) on :8080.
# Replaces both start_llama.sh and start_whisper.sh — Gemma 4 understands the
# user's voice and screenshots directly, so there is no separate STT step.

source "$(dirname "$0")/venv/bin/activate"
python "$(dirname "$0")/litertlm_server.py"
