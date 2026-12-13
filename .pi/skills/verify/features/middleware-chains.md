# Middleware chains

Every router passes through a file-provider chain. `chain-oauth` adds rate limit, secure headers, and Google OAuth through the `oauth` forward-auth service. `chain-no-auth` adds rate limit and secure headers and lets the backend handle its own auth.

## Sub-features

- `chain-oauth-redirect` sends an anonymous request to `auth.<domain>/portals/main/signin` with 303.
- `chain-oauth-no-leak` returns no backend content to an anonymous request.
- `chain-no-auth-pass` passes the request to the backend and returns the backend status.
- `chain-secure-headers` adds all six checked security headers on responses from either chain.
- `chain-pre-redirect` runs a router's redirect middleware before the chain on `pihole-rtr` and `cli-proxy-api-management-rtr`.
- `chain-auth-service` keeps the forward-auth service healthy.

## How to get to it (user POV)

- Open `https://traefik.<domain>`, `https://pihole.<domain>`, or `https://cliproxyapi.<domain>` without a session and land on Google sign-in.
- Call `https://cliproxy.<domain>/v1/...` from an API client with no OAuth cookie and get the backend answer.

## Driving it with verify.sh

Preconditions:

- `$S doctor` reports `oauth` as `running healthy`.
- `VERIFY_RUN` is set.

- **OAuth redirect.** Request the Traefik dashboard anonymously. Run `$S route traefik /`. Status is `303`, the redirect starts with `https://auth.<domain>/portals/main/signin?state=`, and the line shows `secure_headers=6/6`.
- **No leak.** Inspect the saved body from the previous step. Its content is a short `text/plain` redirect body and contains no dashboard HTML.
- **OAuth behind a redirect middleware.** Run `$S route pihole /`. Status is `302` to `https://pihole.<domain>/admin/` with `secure_headers=0/6`. Then run `$S route pihole /admin/`. Status is `303` to the OAuth sign-in with `secure_headers=6/6`.
- **Management page.** Run `$S route cliproxyapi /`. Status is `301` to `https://cliproxyapi.<domain>/management.html`. Then run `$S route cliproxyapi /management.html`. Status is `303` to the OAuth sign-in.
- **No-auth passthrough.** Run `$S route cliproxy /v1/models`. Status is `401` with body `{"error":"Missing API key"}` from the backend and `secure_headers=6/6`.
- **Chain wiring.** Run `$S router traefik-rtr@docker` and `$S router cli-proxy-api-rtr@docker`. Middlewares are `["chain-oauth@file"]` and `["chain-no-auth@file"]`.
- **Auth service.** Run `$S route auth /healthz`. Status is `204`.

## Gotchas

- A router's redirect middleware answers before the chain runs, so that redirect has no secure headers. That is current behavior, not a test failure.
- The `state` query value changes on every request. Assert the prefix, not the full URL.
- Following the 303 chain leads to Google sign-in. Stop at the first 303 and never automate the Google login.
- Rate limiting cannot be proven read-only without a burst of more than 50 requests. Do not test it.
- `docs/app/cliproxyapi.md` says in its first paragraph that the API requires Traefik OAuth. The router uses `chain-no-auth@file`, and the same doc's client section agrees with the router. Trust `$S router`.
