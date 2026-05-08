#!/bin/bash
# Starts the Kokoro TTS server using the local ONNX model files.

source "$(dirname "$0")/venv/bin/activate"
python "$(dirname "$0")/kokoro_server.py"
