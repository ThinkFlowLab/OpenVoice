# Bundled models

- `silero_vad_16k_op15.onnx`: Silero VAD (MIT, `LICENSE-silero-vad`), from snakers4/silero-vad at commit
  `446da2ad95fc90d67a3b12e12ea3f5410b9b3ec4` (`src/silero_vad/data/`).
  SHA-256 `59892301a48e373121ff29ef512598b4e5ff7ebba1a461e05d490fb3c21b354b`.
  Bundled (1.25 MB) so listening needs no download (Local First).

## Optional: speaker labels

Not bundled (opt-in, ~27 MB) — `host/sessions/speakers.py`'s `MODEL_SHA256` pins it, so a mismatched download
is refused rather than silently used. Needs `pip install sherpa-onnx` (see `host/requirements.txt`).

```sh
mkdir -p host/sessions/models/speaker
curl -L -o host/sessions/models/speaker/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx \
  https://huggingface.co/csukuangfj/speaker-embedding-models/resolve/main/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx
export OPENVOICE_SPEAKER_MODEL="$PWD/host/sessions/models/speaker/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx"
```

Bilingual CAM++ (3D-Speaker project, Apache-2.0), mirrored by the sherpa-onnx maintainer on Hugging Face.
