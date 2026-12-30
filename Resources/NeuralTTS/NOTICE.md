# Bundled local neural speech components

FRIDAY's default voice runs entirely on this Mac. The following open-source
components are bundled under `Contents/Resources/NeuralTTS`:

- **Kokoro v1.1-zh** — model `models/kokoro-multi-lang-v1_1` (Chinese + English,
  103 voices; calm female/male presets in FRIDAY default to speaker IDs 8 /
  58 / 81). Project: https://github.com/hexgrad/kokoro
  Model card: https://huggingface.co/hexgrad/Kokoro-82M-v1.1-zh — Apache-2.0
  (see `models/kokoro-multi-lang-v1_1/LICENSE`). The lexicon patches under
  `lexicons/` are MIT-licensed additions for technical / research terms.
- **MeloTTS** — model `models/melo-zh-en` (Chinese + English female voice).
  Project: https://github.com/myshell-ai/MeloTTS — MIT License (see
  `models/melo-zh-en/LICENSE`).
- **sherpa-onnx** — executable `bin/sherpa-onnx-offline-tts`.
  Project: https://github.com/k2-fsa/sherpa-onnx — Apache License 2.0.
- **ONNX Runtime** — dynamic library `bin/libonnxruntime.1.28.2.dylib`
  (symlinked as `libonnxruntime.1.dylib`).
  Project: https://github.com/microsoft/onnxruntime — MIT License.

No speech text or audio leaves the machine when the local neural voice is used.
