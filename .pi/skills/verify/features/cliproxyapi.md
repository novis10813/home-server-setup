# CLIProxyAPI

CLIProxyAPI exposes an OpenAI-compatible API at `https://cliproxy.<domain>/v1`. It requires a Bearer key from `secrets/cli-proxy-api-config.yaml`, lists cloud models from logged-in CLI accounts plus the local Strata model, and answers chat completions for both.

## Sub-features

- `cpa-models-auth` rejects `/v1/models` without a key with 401.
- `cpa-models-list` lists models with a key, including `qwen4-35b-a3b` owned by `Strata`.
- `cpa-chat-cloud` answers a non-streaming chat completion on a cloud model.
- `cpa-chat-local` answers a chat completion on `qwen4-35b-a3b` through AI Server `192.168.0.160:11433`.
- `cpa-chat-stream` streams SSE chunks that end with `data: [DONE]`.
- `cpa-chat-unknown` rejects an unknown model with 400 `model_not_found`.
- `cpa-upstream` reports the model that Strata has loaded, which locates a local-model failure.

## How to get to it (user POV)

- An API client sets base URL `https://cliproxy.<domain>/v1` and header `Authorization: Bearer <key>`.
- The client calls `GET /v1/models` and `POST /v1/chat/completions` with `model` set to an ID from the list.

## Driving it with verify.sh

Preconditions:

- `$S doctor` reports `cli-proxy-api` running and `cliproxy api key readable`.
- `VERIFY_RUN` is set.

- **No key.** Run `$S models --nokey`. Output is `http=401` and `{"error":"Missing API key"}`.
- **Model list.** Run `$S models`. Output is `http=200` with a line `Strata: 1 models` plus counts for the cloud providers (currently `antigravity` and `openai`).
- **Local chat.** Run `$S chat qwen4-35b-a3b`. Output is `http=200` and JSON with `"content":"PONG"`, `"finish":"stop"`, and `"error":null`.
- **Cloud chat.** Pick one ID from the model list with `owned_by` `openai`, for example `gpt-5.6-luna`. Run `$S chat gpt-5.6-luna`. Output is `http=200` with `"content":"PONG"` and `"finish":"stop"`.
- **Streaming.** Run `$S chat qwen4-35b-a3b --stream`. Output is `http=200`, the joined text `PONG`, `sse_events` above 1, and `done=yes`.
- **Unknown model.** Run `$S chat no-such-model`. Output is `http=400` with error code `model_not_found`.
- **Upstream locate.** Only when local chat fails, run `$S strata`. `http=200` with a `loaded` model means the AI Server is fine and the fault is in CLIProxyAPI. Any other result means the AI Server is down or rejects the key.
- **Side effect.** Run `$S prom 'sum by (code) (traefik_router_requests_total{router="cli-proxy-api-rtr@docker"})'` before the chats and again 30 seconds after. The `code=200` counter grows by the number of successful calls.

## Gotchas

- The local model reasons before answering. With a small `max_tokens` it can spend every token on reasoning and return empty content with `finish: length`. The helper sends `max_tokens: 1024`.
- The response `model` for the local alias is the ID Strata has loaded (`qwen4-35b-a3b-gsq-rco-iq3_xxs` on 2026-12-13), not the `qwen4-35b-a3b-ud-q4_k_xl` named in the config and docs. Report the drift and do not count it as a chat failure.
- The cloud model list changes as accounts and providers change. Pick a cloud model from the current `$S models` evidence instead of reusing an old ID.
- Cloud calls spend real account quota. Run one cloud chat per verification, not a loop.
- CLIProxyAPI logs to files in `${DATADIR}/cli-proxy-api/logs/` (`main.log` is root-only), so `docker compose logs cli-proxy-api` is usually empty. Request error logs `error-v1-chat-completions-*.log` are world-readable.
- The management page needs both OAuth and the `remote-management.secret-key`. This map does not drive it.
