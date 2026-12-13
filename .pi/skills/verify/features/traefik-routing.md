# Traefik routing

Traefik sends each request to the service that matches its hostname and entrypoint. Internal services answer only on the LAN and Tailscale entrypoint (443), and the external entrypoint (444, forwarded from WAN 443) answers only for routers that opt in.

## Sub-features

- `route-host` maps `cliproxy.<domain>` to the cli-proxy-api backend.
- `route-unknown` returns 404 for a hostname that no router claims.
- `route-internal-only` returns 404 on the external entrypoint for an internal-only router.
- `route-http-redirect` redirects HTTP to HTTPS with 301 on the same host and path.
- `route-tls` serves a valid `*.<domain>` certificate on 443.
- `route-tailscale` reaches the same router through the Tailscale IP.
- `route-config` shows each router's rule, entrypoints, middlewares, and status in the Traefik API.
- `route-metrics` counts each request in Prometheus under the router name.

## How to get to it (user POV)

- Open `https://<service>.<domain>` from a LAN device that uses Pi-hole for DNS.
- Open the same URL from a tailnet device that uses tailscale-dns.
- Type `http://<service>.<domain>` and get upgraded to HTTPS.
- Reach `https://<service>.<domain>` from the internet, which arrives on entrypoint 444.

## Driving it with verify.sh

Preconditions:

- `$S doctor` reports every line `OK`.
- `VERIFY_RUN` is set by `eval "$($S init)"`.

- **Host match.** Request the API root. Run `$S route cliproxy /`. Status is `200` and the saved body contains `"message":"CLI Proxy API Server"`.
- **Unknown host.** Request a hostname with no router. Run `$S route zz-verify-nonexistent /`. Status is `404` with `ssl_verify=0` (the wildcard cert still covers it).
- **Internal only.** Request the same router on the external entrypoint. Run `$S route cliproxy /v1/models external`. Status is `404`.
- **External opt-in.** Request the OAuth portal on the external entrypoint. Run `$S route auth /portals/main/signin external`. Status is `303`, which proves port 444 routes the routers that list `websecure-external`.
- **HTTP redirect.** Request plain HTTP. Run `$S route cliproxy /v1/models http`. Status is `301` and the redirect is `https://cliproxy.<domain>/v1/models`.
- **TLS.** Every `route` line on 443 shows `ssl_verify=0`. `$S doctor` also prints the certificate's remaining days.
- **Tailscale path.** Run `$S route cliproxy /v1/models tailscale`. Status is `401` (missing API key), the same as on the LAN path.
- **Router config.** Run `$S router cli-proxy-api-rtr@docker`. The output shows rule ``Host(`cliproxy.<domain>`)``, entryPoints `["websecure-internal"]`, middlewares `["chain-no-auth@file"]`, and status `enabled`.
- **All routers.** Run `$S routers`. Every row has a middleware other than `NONE` and status `enabled`.
- **Metrics.** Run `$S prom 'sum by (code) (traefik_router_requests_total{router="cli-proxy-api-rtr@docker"})'`, make one request, wait 30 seconds, and run it again. The counter for the returned code grows by at least 1.

## Gotchas

- Traefik splits a router with two entrypoints into one router per entrypoint. `oauth-rtr` appears as `websecure-internal-oauth-rtr@docker` and `websecure-external-oauth-rtr@docker`.
- The access log excludes status 200 to 203 (`accessLog.filters.statusCodes=204-299,400-499,500-599`). Use Prometheus to prove a 200 reached the router.
- The access log records host requests from the `socket_proxy` gateway `192.168.91.1`, not from `127.0.0.1`.
- Port 444 normally receives WAN traffic only. The `external` mode uses `--resolve` to `127.0.0.1:444` to test it from the host.
- `sniStrict: true` rejects TLS without a matching SNI. Always use the hostname, never `https://192.168.0.13/`.
- Traefik watches `appdata/traefik/rules/`. Editing a rule file applies at once to production, so a verification run must not touch it.
