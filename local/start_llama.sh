#!/bin/bash
# Starts llama-server with Gemma 4 E2B vision support.
# Both the main model and mmproj (vision projector) are required.

llama-server \
  -m /Users/harrif/.cache/huggingface/hub/models--ggml-org--gemma-4-E2B-it-GGUF/snapshots/a1dac71d3ab220618f5a7573a52acdc4baf3ae3b/gemma-4-E2B-it-Q8_0.gguf \
  --mmproj /Users/harrif/.cache/huggingface/hub/models--ggml-org--gemma-4-E2B-it-GGUF/snapshots/a1dac71d3ab220618f5a7573a52acdc4baf3ae3b/mmproj-gemma-4-E2B-it-Q8_0.gguf \
  -ngl 99 \
  -c 65536 \
  --port 8080 \
  -b 4096 \
  -ub 2048
