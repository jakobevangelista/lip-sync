<p align="center">
  <img src="Resources/AppIcon.png" width="128" height="128" alt="LipSync app icon">
</p>

# LipSync

A lightweight, native macOS menu-bar dictation app that syncs your voice straight to your keyboard. Hit `⌘⇧S`, speak, hit `⌘⇧S` again, and LipSync transcribes locally on the Apple Neural Engine (ANE) and types the text right at your cursor.

## Features

- **Live streaming on the Apple Neural Engine** via [FluidAudio](https://github.com/FluidInference/FluidAudio): **Parakeet Unified 0.6B** transcribes continuously while you speak with a live rolling preview in the HUD, so even multi-minute dictations finish immediately when you stop.
- **Decoder-level acoustic vocabulary boosting**: NVIDIA's **CTC 110M** word spotter scores your custom project names, libraries, and jargon directly against audio log-probabilities on both live streaming and batch models.
- **Global shortcuts** via Carbon `RegisterEventHotKey`: `⌘⇧S` to start/stop dictation (consumes the shortcut cleanly so foreground apps don't open Save As; supports both Toggle and Push-to-Talk modes, plus `Esc` to cancel) and `⌥⌘⇧S` to toggle History & Settings from anywhere.
- **Direct keyboard typing** via `CGEvent` Unicode keystrokes (without touching your clipboard), plus an optional instant clipboard-paste mode that preserves and restores your clipboard.
- **Non-activating floating HUD** with real-time mic waveform bars that never steals focus from the window you're typing into.
- **Audio cleanup**: Leading/trailing silence trimming, quiet-mic normalization, microphone selector, and optional **LocalVQE** neural noise suppression & dereverberation (4.8M params) before transcription.
- **Transcript cleanup**: Instant 0 ms filler/stutter cleanup, optional macOS 26 **Apple Intelligence** (`FoundationModels`) on-device rewrite, and custom word replacements (e.g., `lip sync → LipSync`, `t3 code → T3 Code`).
- **Persistent History & Settings window**: Searchable history saved to `~/Library/Application Support/LipSync/history.json` with raw vs cleaned inspection, model cache management, and Launch at Login.
- **Switchable lightweight models** right from the menu bar:
  - **Parakeet Unified (Live)** *(default, ~600 MB)* — NVIDIA Parakeet Unified 0.6B (int8 ANE); streams continuously while you talk with punctuation & capitalization.
  - **Parakeet Ultra** *(~630 MB)* — post-trained NVIDIA Parakeet TDT 0.6B v3; best batch accuracy (2.13% LibriSpeech clean) across 25 languages at ~125× real-time on ANE.
  - **Bark 3.0 Clean** *(~410 MB)* — English dictation post-training of Parakeet v3 that automatically strips filler words ("um", "uh"), false starts, and repeats.
  - **Phonon-2.5** *(~358 MB)* — ultra-compact multilingual Parakeet v3-family checkpoint (~159× real-time on ANE).
  - **Parakeet TDT v3** *(~480 MB)* — classic NVIDIA Parakeet TDT 0.6B v3.

## Build & Run (macOS 15+, Apple Silicon)

```sh
./Scripts/build-app.sh release
open ./build/LipSync.app
```

First launch will download the selected Core ML model into `~/Library/Application Support/FluidAudio/Models/` and request:
1. **Microphone** permission (to hear you when `⌘⇧S` is triggered)
2. **Accessibility** permission (to type transcribed text into other apps)

## CLI Self-Test

Verify the Core ML / Apple Neural Engine pipeline directly from the terminal:

```sh
say -o /tmp/lipsync-test.wav --data-format=LEF32@16000 "Testing LipSync live streaming with Inngest and T3 Code on the Apple Neural Engine."
./build/LipSync.app/Contents/MacOS/LipSync --self-test /tmp/lipsync-test.wav --model parakeet-unified --vocab "LipSync:lip sync;Inngest:in gist,ingest;T3 Code:t three code"
./build/LipSync.app/Contents/MacOS/LipSync --self-test /tmp/lipsync-test.wav --model parakeet-ultra --denoise
```

## Layout

- `Sources/LipSyncCore/`: Model catalog, preferences, audio preprocessing (silence trimming, quiet-mic boost, downmixing), deterministic transcript cleanup, custom replacements, and JSON history store.
- `Sources/LipSync/Audio/`: `AVAudioEngine` microphone capture, CoreAudio input device enumeration, and 16 kHz resampling.
- `Sources/LipSync/Engine/`: `FluidAudio` Core ML Parakeet lifecycle, `LocalVQE` neural denoiser, and optional macOS 26 Apple Intelligence (`FoundationModels`) transcript refiner.
- `Sources/LipSync/System/`: Carbon global hotkey manager, TCC permissions monitor, Login Item manager, and `CGEvent` / clipboard text injector.
- `Sources/LipSync/State/`: `DictationCoordinator` state machine.
- `Sources/LipSync/UI/`: Native SwiftUI `MenuBarExtra` popover, `HistoryAndSettingsView` (`NSWindowController`), and non-activating floating pill HUD.
