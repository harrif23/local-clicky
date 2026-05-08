#!/bin/bash
# Starts whisper-server using the model files from OpenSuperWhisper.

GGML_METAL_PATH_RESOURCES="$(brew --prefix whisper-cpp)/share/whisper-cpp" \
whisper-server \
  --model ~/Library/Application\ Support/ru.starmel.OpenSuperWhisper/whisper-models/ggml-large-v3-turbo.bin \
  --host 127.0.0.1 \
  --port 2022 \
  --inference-path "/v1/audio/transcriptions" \
  --convert
