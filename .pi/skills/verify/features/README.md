# Home server gateway verification map

This directory is the maintained source for verifying the user-facing behavior of the home server gateway at `/opt/docker`. Read this index before driving anything, then use the matching feature file as the recipe.

## Baseline preconditions

- Work from `/opt/docker` with `S=.pi/skills/verify/scripts/verify.sh`.
- Create the evidence directory with `eval "$($S init)"`.
- Run `$S doctor` and require every line to be `OK`.
- The services are the live production instance. Never start, stop, restart, recreate, or exec into a container, and never write to service data or `appdata/traefik/rules/`.
- Hostnames below use `<domain>` for `DOMAINNAME_1` from `.env`. Pass only the subdomain label to the helper.

## Driving conventions

- Prefer the user path: the hostname through Traefik on port 443. Direct container or AI Server probes only locate faults.
- The helper reads `.env` with `grep` and never sources it.
- Expected results are literal. A mismatch is a failure to report, not a reason to loosen the check.
- Keep chat prompts tiny. Each call spends real provider quota or local GPU time.
- Do not burst requests. Every chain includes `middlewares-rate-limit` (average 100, burst 50).

## Proof and skip reporting

- Route proof includes the status line, the `Location` header, the secure-header count, and the saved headers file.
- API proof includes the request body, the response body, and the HTTP status.
- DNS proof includes the dig status and the answer section.
- A side-effect proof includes a Prometheus counter read before the action and again after 30 seconds.
- Record the feature file and sub-feature ID with every artifact.
- Report an unreachable path with the attempted command and the unmet precondition.
- OAuth-protected pages are verified only up to the sign-in redirect. Never report a logged-in page as verified.

## Feature entry contract

Each feature file starts with an H1 title and one paragraph describing the user-visible behavior. It then uses exactly four H2 sections in this order.

1. `Sub-features` lists short IDs with one line for each behavior.
2. `How to get to it (user POV)` lists every user entry point.
3. `Driving it with verify.sh` starts with `Preconditions:` and uses labeled bullets that pair each user action with an exact command and observable result.
4. `Gotchas` lists traps that can waste or invalidate a verification run.

## Features

- [Traefik routing](./traefik-routing.md) covers host routing, internal and external entrypoints, the HTTP to HTTPS redirect, TLS, and the Tailscale path.
- [Middleware chains](./middleware-chains.md) covers `chain-oauth` and `chain-no-auth`, secure headers, and the redirect middlewares in front of OAuth.
- [CLIProxyAPI](./cliproxyapi.md) covers `/v1/models`, chat completions on a cloud model and on the local Strata model, streaming, and errors.
- [new-api](./new-api.md) covers the `llm.<domain>` gateway: `/v1` token auth, models, chat completions, streaming, Anthropic `/v1/messages`, and the OAuth-protected UI.
- [Internal DNS](./internal-dns.md) covers Pi-hole wildcard answers, upstream resolution, ad blocking, and tailscale-dns answers.
- [ASR service](./asr.md) covers the `desktop` (`192.168.0.160:8000`) SenseVoiceSmall transcription API, optional `ChineseErrorCorrector4-4B` correction, OpenCC `s2twp` conversion, and per-stage pipeline logs.

## Not yet mapped

- `chain-basic-auth` (webdav), `chain-immich`, `chain-jellyseerr`, `chain-couchdb`, and `chain-no-auth-relaxed`.
- The CLIProxyAPI management page after OAuth login.
