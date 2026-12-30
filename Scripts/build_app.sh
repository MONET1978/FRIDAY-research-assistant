#!/bin/bash
# Builds FRIDAY.app without Xcode. Requires macOS 14+, Apple Silicon and the
# Swift command line tools (swiftc).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/.build"
APP="$BUILD/FRIDAY.app"
SDK="$(xcrun --show-sdk-path)"
ARCH="${FRIDAY_ARCH:-${AETHER_ARCH:-$(uname -m)}}"
TARGET="${ARCH}-apple-macos14.0"

echo "==> Building FRIDAY for ${TARGET}"
mkdir -p "$BUILD/tmp" "$BUILD/modulecache"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

export TMPDIR="$BUILD/tmp"
export CLANG_MODULE_CACHE_PATH="$BUILD/modulecache"

SOURCES=("$ROOT"/Sources/*.swift)
swiftc \
  -O \
  -swift-version 5 \
  -target "$TARGET" \
  -sdk "$SDK" \
  -module-cache-path "$BUILD/modulecache" \
  -framework AppKit \
  -framework Accelerate \
  -framework AVFoundation \
  -framework Carbon \
  -framework Combine \
  -framework Metal \
  -framework MetalKit \
  -framework NaturalLanguage \
  -framework PDFKit \
  -framework QuartzCore \
  -framework Security \
  -framework Speech \
  -framework SwiftUI \
  -framework UniformTypeIdentifiers \
  "${SOURCES[@]}" \
  -o "$APP/Contents/MacOS/FRIDAY"

cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
if [ -f "$ROOT/Resources/chatgpt_classic_profile.json" ]; then
  cp "$ROOT/Resources/chatgpt_classic_profile.json" "$APP/Contents/Resources/chatgpt_classic_profile.json"
elif [ -f "$ROOT/Resources/chatgpt_classic_profile.example.json" ]; then
  cp "$ROOT/Resources/chatgpt_classic_profile.example.json" "$APP/Contents/Resources/chatgpt_classic_profile.json"
  echo "==> Note: 使用脱敏示例档案（未找到本地 chatgpt_classic_profile.json）"
fi
if [ -d "$ROOT/Resources/KnowledgeSeed" ]; then
  mkdir -p "$APP/Contents/Resources/KnowledgeSeed"
  cp "$ROOT/Resources/KnowledgeSeed/"* "$APP/Contents/Resources/KnowledgeSeed/" 2>/dev/null || true
fi
if [ -d "$ROOT/Resources/NeuralTTS" ]; then
  rm -rf "$APP/Contents/Resources/NeuralTTS"
  cp -R "$ROOT/Resources/NeuralTTS" "$APP/Contents/Resources/NeuralTTS"
fi
if [ -d "$ROOT/Resources/NeuralASR" ]; then
  rm -rf "$APP/Contents/Resources/NeuralASR"
  cp -R "$ROOT/Resources/NeuralASR" "$APP/Contents/Resources/NeuralASR"
fi
if [ ! -f "$ROOT/Resources/NeuralTTS/models/melo-zh-en/model.onnx" ] \
   || [ ! -f "$ROOT/Resources/NeuralTTS/models/kokoro-multi-lang-v1_1/model.onnx" ] \
   || [ ! -f "$ROOT/Resources/NeuralASR/models/ggml-large-v3-turbo-q5_0.bin" ]; then
  echo "==> Note: 语音/Whisper 模型尚未下载；先运行 ./Scripts/fetch_resources.sh 再重新构建（当前仍可用系统语音与 Apple 识别）"
fi
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Ad-hoc sign so macOS can attribute microphone / speech permissions to the app.
# No Developer ID is required for local use. Rebuilding changes the cdhash, so
# macOS may ask for Keychain access again after a rebuild; see README.
xattr -cr "$APP" 2>/dev/null || true
NEURAL="$APP/Contents/Resources/NeuralTTS"
if [ -x "$NEURAL/bin/sherpa-onnx-offline-tts" ]; then
  codesign --force --sign - "$NEURAL/bin/sherpa-onnx-offline-tts"
  for lib in "$NEURAL/bin/"*.dylib; do
    if [ -f "$lib" ] && [ ! -L "$lib" ]; then
      codesign --force --sign - "$lib"
    fi
  done
fi
ASR="$APP/Contents/Resources/NeuralASR"
if [ -x "$ASR/bin/whisper-cli" ]; then
  codesign --force --sign - "$ASR/bin/whisper-cli"
  for lib in "$ASR/lib/"*.dylib; do
    if [ -f "$lib" ] && [ ! -L "$lib" ]; then
      codesign --force --sign - "$lib"
    fi
  done
fi
codesign --force --sign - --identifier com.brinley.friday "$APP"
codesign --verify --strict "$APP"

echo "==> Built: $APP"
du -sh "$APP" | awk '{print "    size: "$1}'
echo "    binary: $(file -b "$APP/Contents/MacOS/FRIDAY")"
