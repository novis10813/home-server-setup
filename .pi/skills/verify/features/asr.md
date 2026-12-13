# ASR service (SenseVoiceSmall + Corrector + OpenCC)

The ASR service on `desktop` (`http://192.168.0.160:8000`) exposes an OpenAI-compatible audio transcription API backed by SenseVoiceSmall (CPU), optional Chinese text correction via `ChineseErrorCorrector4-4B` (llama.cpp sidecar), and OpenCC `s2twp` conversion on `/v1/audio/transcriptions`. Every transcription request logs all three pipeline stages (`[asr]`, `[correct]`, `[opencc:<config>]`) under an 8-character request ID.

## Sub-features

- `asr-health` reports service health, CPU device, loaded `sensevoice` model, corrector enabled status, and active OpenCC config (`s2twp`).
- `asr-models` lists available FunASR models and marks `sensevoice` and `sensevoice-correct` as `ready=true`.
- `asr-transcribe-opencc` transcribes a Mandarin audio clip with `model=sensevoice` (punctuation via `use_itn=True` + OpenCC `s2twp`), returning strict OpenAI `{"text": "..."}`.
- `asr-transcribe-correct` runs the full `asr -> correct -> opencc` pipeline via OpenAI-compatible `model=sensevoice-correct`, returning strict `{"text": "..."}` for `json` and `text` + `raw_text` for `verbose_json`.
- `asr-correct-direct` runs `POST /v1/correct` directly against `ChineseErrorCorrector4-4B` (Simplified Chinese, no OpenCC) to verify phonetic typo correction in isolation.
- `asr-pipeline-logs` records `[asr]`, `[correct]`, and `[opencc:s2twp]` lines with latency and request ID in `funasr-api` container logs on `desktop`.

## How to get to it (user POV)

- An OpenAI-compatible client (or `curl`) calls `POST http://192.168.0.160:8000/v1/audio/transcriptions` with multipart form fields `file=@<audio>` and `model=sensevoice` (fast, ASR + OpenCC) or `model=sensevoice-correct` (ASR + corrector + OpenCC). `model=whisper-1` aliases to `sensevoice`.
- For `raw_text` and metadata, pass standard `response_format=verbose_json`. Legacy `-F correct=true` remains accepted for backward compatibility.
- To test the Chinese corrector directly without audio, call `POST http://192.168.0.160:8000/v1/correct` with JSON `{"text": "..."}`.
- No authentication is required; the service binds to LAN IP `192.168.0.160:8000` only.

## Driving it with verify.sh

Preconditions:

- `desktop` (`192.168.0.160`) is reachable over LAN and SSH alias `desktop` works.
- `VERIFY_RUN` is set (`eval "$($S init)"`).

- **Health and models.** Run `$S asr-health`. Output is `health_http=200 models_http=200`, JSON with `"status":"ok"`, `"models_loaded":["sensevoice"]`, `"corrector":true`, `"opencc":{"enabled":true,"config":"s2twp"}`, and both `sensevoice	ready=true` and `sensevoice-correct	ready=true`.
- **Transcribe with OpenCC.** Run `$S asr-transcribe`. Output is `http=200` and strict `{"text":"甚至出現交易幾乎停滯的情況。"}` (Traditional Chinese with punctuation).
- **Transcribe with correction + OpenCC.** Run `$S asr-transcribe --correct` (strict `{"text":"..."}`) and `$S asr-transcribe --correct --verbose` (`http=200`, `model="sensevoice-correct"`, non-empty Traditional Chinese `text`, and `raw_text` containing `甚至出现交易几乎停滞的情况。`).
- **Direct phonetic correction.** Run `$S asr-correct '这个方案的布署流程还没有完全搞定。'`. Output is `http=200` and JSON with `"text":"这个方案的部署流程还没有完全搞定。"` (Simplified Chinese, `布署 -> 部署`).
- **Pipeline stage logs.** Run `$S asr-logs 30` right after the transcription calls. Output shows matching 8-char `[<req_id>]` entries for `[asr]`, `[correct]`, and `[opencc:s2twp]` with per-stage durations.

## Gotchas

- `desktop` (`192.168.0.160`) is a separate host from the home server, so `$S doctor` does not fail if `desktop` is offline. Always run `$S asr-health` first when verifying ASR.
- `ChineseErrorCorrector4-4B` runs on CPU (Q4_K_M, 8 threads) and takes ~5 seconds per sentence. Long audio clips are split at 120-character sentence boundaries, so latency scales linearly with sentence count.
- On the short, context-free default sample sentence (`甚至出现交易几乎停滞的情况。`), `ChineseErrorCorrector4-4B` over-corrects `交易` to `胶质` (`膠質` after OpenCC). Verify `asr-transcribe-correct` by confirming `http=200`, Traditional Chinese `text`, and intact `raw_text`, and test actual phonetic typo fixes via `asr-correct-direct`.
- `/v1/correct` intentionally does not run OpenCC; it returns Simplified Chinese so corrector behavior can be evaluated independently of conversion.
- `$S asr-transcribe` caches the default FunASR sample WAV inside `$VERIFY_RUN/asr-sample.wav` when no local file is passed, so the first run needs outbound access to `isv-data.oss-cn-hangzhou.aliyuncs.com` unless `/tmp/asr-sample.wav` already exists.
