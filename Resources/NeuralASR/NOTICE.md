# Bundled local speech recognition (Whisper)

FRIDAY's accurate transcription pass runs entirely on this Mac:

- **whisper.cpp** (v1.9.6, MIT License) — `bin/whisper-cli` and the bundled
  `lib/libwhisper.1.dylib`, `lib/libggml*.dylib`, `lib/libomp.dylib`.
  Project: https://github.com/ggml-org/whisper.cpp (see `LICENSE-whisper.cpp.txt`).
- **ggml** (MIT License, see `LICENSE-ggml.txt`) and **LLVM OpenMP runtime**
  (Apache-2.0 with LLVM Exception, see `LICENSE-libomp.txt`) are bundled as
  shared libraries used by whisper.cpp.
- **Whisper large-v3-turbo** (q5_0 GGML weights) — `models/ggml-large-v3-turbo-q5_0.bin`.
  Model: https://huggingface.co/ggerganov/whisper.cpp (original OpenAI Whisper, MIT).

Audio is recorded only in memory for the current utterance, written briefly to
`Application Support/FRIDAY/ASR/tmp` for local inference, and deleted afterwards.
Nothing is sent to any server by the Whisper path.
