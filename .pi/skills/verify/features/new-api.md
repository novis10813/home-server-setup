# new-api

new-api is the LLM gateway at `https://llm.<domain>`. The `/v1` API (OpenAI chat completions and Anthropic `/v1/messages`) skips OAuth and is protected by a new-api token. Every other path, including the admin UI, sits behind OAuth. Channels: `cliproxyapi` (cloud models), `strata` (`qwen4-35b-a3b` direct to the AI Server), and `LocalASR` (`sensevoice` and `sensevoice-correct` on `/v1/audio/transcriptions`, direct to the AI Server ASR).

## Sub-features

- `newapi-auth` rejects `/v1/models` without a key with 401 and accepts the verify token with 200.
- `newapi-models` lists the models the token can use, grouped by `owned_by`.
- `newapi-chat` answers a non-streaming chat completion.
- `newapi-stream` streams SSE chunks that end with `data: [DONE]`.
- `newapi-messages` answers an Anthropic-format `POST /v1/messages`.
- `newapi-audio` transcribes a multipart upload on `POST /v1/audio/transcriptions` through the `LocalASR` channel.
- `newapi-ui-oauth` redirects an anonymous browser request on `/` to the OAuth sign-in with 303.

## How to get to it (user POV)

- An OpenAI client sets base URL `https://llm.<domain>/v1` and header `Authorization: Bearer sk-...`, then calls `GET /v1/models` and `POST /v1/chat/completions`.
- An audio client (for example an iPhone Shortcut) posts multipart `file=<audio>` and `model=sensevoice` to `https://llm.<domain>/v1/audio/transcriptions` with the same `Authorization` header.
- An Anthropic client sets base URL `https://llm.<domain>` and header `x-api-key: sk-...`, then calls `POST /v1/messages`.
- An admin opens `https://llm.<domain>/` in a browser and signs in through OAuth, then manages channels, tokens, and logs.

## Driving it with verify.sh

Preconditions:

- `$S doctor` reports `new-api` running and healthy, and `new-api verify token readable`.
- `VERIFY_RUN` is set.
- `secrets/new-api-verify-token` holds a token named `verify` created in the new-api UI.

- **No key (`newapi-auth`).** Run `$S newapi-models --nokey`. Output is `http=401` and an error JSON with `"type":"new_api_error"`.
- **Valid key (`newapi-auth`, `newapi-models`).** Run `$S newapi-models`. Output is `http=200` and one `<owner>: N models` line per `owned_by`. With no channels the line is `0 models`.
- **Chat (`newapi-chat`).** Pick a model ID from the `newapi-models` evidence file. Run `$S newapi-chat <model>`. Output is `http=200` and JSON with `"content":"PONG"`, `"finish":"stop"`, and `"error":null`. With no channels the output is `http=404` and `"code":"model_not_found"`, which is the expected result before PR3.
- **Streaming (`newapi-stream`).** Run `$S newapi-chat <model> --stream`. Output is `http=200`, the joined text `PONG`, `sse_events` above 1, and `done=yes`.
- **Anthropic format (`newapi-messages`).** Run `$S newapi-messages <model>`. Output is `http=200` and JSON with `"type":"message"`, `"content":"PONG"`, `"stop":"end_turn"`, and `"error":null`. Without a channel the error JSON shows `model_not_found`.
- **Audio (`newapi-audio`).** Run `$S newapi-audio sensevoice wav`, then `mp3` and `m4a`. Each output is `http=200` and JSON with a string `text` and `"error":null`. The probe is a 2-second 440 Hz tone, so `text` is short noise such as `🎼I.`, not speech. Run `$S newapi-audio sensevoice webm`. Output is `http=500` with `"code":"count_token_failed"`, which is the expected result. `$S newapi-audio sensevoice-correct wav` returns `http=200` after about 5 to 10 seconds.
- **UI behind OAuth (`newapi-ui-oauth`).** Run `$S route llm /`. Status is `303`, the redirect starts with `https://auth.<domain>/portals/main/signin?state=`, and the line shows `secure_headers=6/6`.
- **Side effect.** Run `$S prom 'sum by (code) (traefik_router_requests_total{router="new-api-rtr@docker"})'` before the chats and again 30 seconds after. The `code=200` counter grows by the number of successful calls.

## Gotchas

- The verify token is a new-api token string (`sk-...`). new-api returns 401 `Invalid token` for a missing, disabled, or expired token, so a 401 with the key means a token problem and not a routing problem.
- new-api strips the `-low`, `-medium`, and `-high` suffixes from a model name unless `global.thinking_model_blacklist` is `["re:.*"]`. A request for `claude-sonnet-5-5-low` then looks up `claude-sonnet-5-5` and can fail with `model_not_found`. Check that setting before reporting a missing model.
- webm audio fails duration parsing in new-api (500 `count_token_failed`). Clients must upload wav, mp3, m4a, ogg, or flac.
- `newapi-audio` encodes mp3, m4a, and webm with `ffmpeg` on the host.
- On the non-speech tone, `sensevoice-correct` can return the corrector's explanation text instead of a sentence. Judge that model by `http=200` only, and check correction quality with the `asr` feature.
- The `/v1` router has priority 100 and no OAuth. The UI router has priority 10 and OAuth, so a `/v1` path never reaches the sign-in redirect.
- `/v1/messages` takes the key in `x-api-key`, not in `Authorization`. The helper sends the header and also `anthropic-version: 2023-06-01`.
- Chats spend real provider quota or GPU time. Run one chat per verification, not a loop.
- The helper keeps the token out of evidence. After a run, `grep -rlF "$(cat secrets/new-api-verify-token)" "$VERIFY_RUN" | wc -l` must print `0`.
