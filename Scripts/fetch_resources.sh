#!/bin/bash
# Downloads the third-party speech models and runtime files that are not
# committed to Git (because they are several hundred MB each).
#
# Usage: ./Scripts/fetch_resources.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RES="$ROOT/Resources"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/friday-fetch.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$RES/NeuralTTS/bin" "$RES/NeuralTTS/models" "$RES/NeuralASR/lib" "$RES/NeuralASR/models"

fetch() {
  local url="$1" out="$2"
  echo "==> Downloading $(basename "$out")"
  curl -fL --retry 3 --retry-delay 2 -o "$out" "$url"
}

# ---------------------------------------------------------------------------
# 1. sherpa-onnx offline TTS runtime (binary + ONNX Runtime dylib)
# ---------------------------------------------------------------------------
if [ ! -x "$RES/NeuralTTS/bin/sherpa-onnx-offline-tts" ] || [ ! -f "$RES/NeuralTTS/bin/libonnxruntime.1.28.2.dylib" ]; then
  SHERPA_TAR="$TMP/sherpa.tar.bz2"
  fetch "https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.4/sherpa-onnx-v2.0.4-onnxruntime-1.28.2-osx-arm64-shared.tar.bz2" "$SHERPA_TAR"
  tar xjf "$SHERPA_TAR" -C "$TMP"
  SHERPA_DIR="$TMP/sherpa-onnx-v2.0.4-onnxruntime-1.28.2-osx-arm64-shared"
  cp "$SHERPA_DIR/bin/sherpa-onnx-offline-tts" "$RES/NeuralTTS/bin/"
  cp "$SHERPA_DIR/lib/libonnxruntime.1.28.2.dylib" "$RES/NeuralTTS/bin/"
  chmod +x "$RES/NeuralTTS/bin/sherpa-onnx-offline-tts"
  ln -sf libonnxruntime.1.28.2.dylib "$RES/NeuralTTS/bin/libonnxruntime.1.dylib"
  rm -rf "$TMP"/sherpa*
else
  echo "==> sherpa-onnx runtime already present"
fi

# ---------------------------------------------------------------------------
# 2. Kokoro v1.1-zh fp32 model
# ---------------------------------------------------------------------------
KOKORO_DIR="$RES/NeuralTTS/models/kokoro-multi-lang-v1_1"
if [ ! -f "$KOKORO_DIR/model.onnx" ] || [ ! -f "$KOKORO_DIR/voices.bin" ]; then
  KOKORO_TAR="$TMP/kokoro.tar.bz2"
  fetch "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/kokoro-multi-lang-v1_1.tar.bz2" "$KOKORO_TAR"
  tar xjf "$KOKORO_TAR" -C "$RES/NeuralTTS/models"
  # Keep only the files FRIDAY uses; drop unused espeak data and the British
  # English lexicon duplicate.
  rm -rf "$KOKORO_DIR/espeak-ng-data" "$KOKORO_DIR/dict" "$KOKORO_DIR/lexicon-gb-en.txt"
  rm -f "$KOKORO_TAR"
else
  echo "==> Kokoro v1.1-zh model already present"
fi

# ---------------------------------------------------------------------------
# 3. MeloTTS zh-en fp32 model
# ---------------------------------------------------------------------------
MELO_DIR="$RES/NeuralTTS/models/melo-zh-en"
if [ ! -f "$MELO_DIR/model.onnx" ] || [ ! -f "$MELO_DIR/tokens.txt" ]; then
  MELO_TAR="$TMP/melo.tar.bz2"
  fetch "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/vits-melo-tts-zh_en.tar.bz2" "$MELO_TAR"
  tar xjf "$MELO_TAR" -C "$RES/NeuralTTS/models"
  rm -rf "$MELO_DIR/espeak-ng-data" "$MELO_DIR/dict"
  rm -f "$MELO_TAR"
else
  echo "==> MeloTTS model already present"
fi

# ---------------------------------------------------------------------------
# 4. Whisper large-v3-turbo q5_0 (GGML) for whisper.cpp
# ---------------------------------------------------------------------------
WHISPER_MODEL="$RES/NeuralASR/models/ggml-large-v3-turbo-q5_0.bin"
if [ ! -s "$WHISPER_MODEL" ]; then
  echo "==> Downloading Whisper large-v3-turbo q5_0 (~547 MB)"
  if ! curl -fL --retry 3 --retry-delay 2 -o "$WHISPER_MODEL" \
      "https://hf-mirror.com/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin"; then
    echo "==> hf-mirror failed, trying huggingface.co"
    curl -fL --retry 3 --retry-delay 2 -o "$WHISPER_MODEL" \
      "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin"
  fi
else
  echo "==> Whisper model already present"
fi

# ---------------------------------------------------------------------------
# Sanity checks
# ---------------------------------------------------------------------------
for f in \
  "$RES/NeuralTTS/bin/sherpa-onnx-offline-tts" \
  "$RES/NeuralTTS/models/kokoro-multi-lang-v1_1/model.onnx" \
  "$RES/NeuralTTS/models/melo-zh-en/model.onnx" \
  "$RES/NeuralASR/bin/whisper-cli" \
  "$RES/NeuralASR/lib/libwhisper.1.dylib" \
  "$RES/NeuralASR/lib/libggml.1.dylib" \
  "$RES/NeuralASR/lib/libggml-base.1.dylib" \
  "$RES/NeuralASR/lib/libomp.dylib" \
  "$WHISPER_MODEL"; do
  if [ ! -s "$f" ]; then
    echo "ERROR: missing required file: $f" >&2
    exit 1
  fi
done

echo
echo "All speech resources are ready."
echo "Next steps:"
echo "  1) ./Scripts/build_app.sh"
echo "  2) ./Scripts/install.sh"
echo "  3) 知识库索引不随仓库分发，可在 App 的“知识库”页点击重建，或运行 FRIDAY --build-kb"
