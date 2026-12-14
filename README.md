# ZMTranslate

Native macOS floating-overlay real-time Chinese ↔ English voice translator powered by local Whisper (Metal GPU), local 3D-Speaker CAM++ voiceprint verification, and configurable online/on-device translation engines.

## Scope

Designed for bilingual meetings, classes, interviews, and video watching on macOS. Captures microphone and/or native system audio (`ScreenCaptureKit`, no virtual audio driver required), transcribes speech locally with streaming previews, distinguishes "Me" vs "Other" via voiceprint or dual-track audio, provides spoken reply suggestions when asked a question, and organizes recordings into searchable topic sessions with AI summaries and Markdown/TXT export.

## Getting started

### Prerequisites

- macOS 15+ (Apple Silicon recommended) & Swift 6.0+
- [whisper.cpp](https://github.com/ggerganov/whisper.cpp) via Homebrew (`brew install whisper-cpp`) and a GGML model (recommended: `ggml-large-v3-turbo-q5_0.bin`) in `~/Library/Application Support/ZMTranslate/models/`
- `ffmpeg` (`brew install ffmpeg`) for offline audio/video file import
- Optional: Python 3 with `numpy` + `onnxruntime` and `3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx` in `~/Library/Application Support/ZMTranslate/models/` for cross-lingual voiceprint verification

### Test, build, and launch

```bash
swift test
./scripts/build_app.sh
open dist/ZMTranslate.app
```

Install into `/Applications`:

```bash
ditto dist/ZMTranslate.app /Applications/ZMTranslate.app
open /Applications/ZMTranslate.app
```

### Configuration

- **Translation engines**: Google Translate (no key), MyMemory (no key), Apple System Translation (on-device), or **OpenAI-compatible API** with local multi-profile switching (OpenAI, DeepSeek, OpenRouter, or custom proxies stored locally in `~/Library/Application Support/ZMTranslate/settings.json`).
- **Translation policies**: `中英互转` (both ways), `仅英→中` (record Chinese without translating), `仅中→英` (record English without translating), or `不翻译` (local transcription only).
- **Audio sources**: Microphone only, Microphone + System Audio dual-track (with cross-track echo deduplication), or System Audio only.
