# Internal DNS

LAN clients use Pi-hole, which answers every name under `<domain>` with the LAN IP of Traefik and forwards other names upstream with ad blocking. Tailnet clients use tailscale-dns, which answers `<domain>` names with the host's Tailscale IP and forwards other names to Pi-hole.

## Sub-features

- `dns-lan-wildcard` answers any `*.<domain>` A query on Pi-hole with `192.168.0.13`.
- `dns-lan-apex` answers the bare `<domain>` with `192.168.0.13`.
- `dns-upstream` resolves a public name through Pi-hole's upstreams.
- `dns-block` answers a gravity-blocked name with `0.0.0.0`.
- `dns-tailscale-wildcard` answers `*.<domain>` on tailscale-dns with the Tailscale IP `100.99.167.18`.
- `dns-tailscale-forward` forwards public and blocked names from tailscale-dns to Pi-hole.
- `dns-aaaa` returns no usable IPv6 address for `<domain>` names.

## How to get to it (user POV)

- A LAN device with DNS `192.168.0.13` opens `https://<service>.<domain>`.
- A tailnet device with DNS `100.99.167.18` opens the same URL.
- The host itself resolves through `/etc/resolv.conf`, which lists `192.168.0.13` first.

## Driving it with verify.sh

Preconditions:

- `$S doctor` reports `pihole` as `running healthy` and `tailscale-dns` running.
- `VERIFY_RUN` is set.

- **LAN wildcard.** Run `$S dns cliproxy` and `$S dns zz-verify-nonexistent`. Both return `NOERROR` with `192.168.0.13`.
- **LAN bind.** Run `$S dns cliproxy 192.168.0.13`. The answer is `192.168.0.13`, which proves the LAN IP port binding.
- **LAN apex.** Run `$S dns @`. The answer is `192.168.0.13`.
- **Upstream.** Run `$S dns example.com`. Status is `NOERROR` with a public IP.
- **Blocking.** Run `$S dns doubleclick.net`. The answer is `0.0.0.0`.
- **Tailscale wildcard.** Run `$S dns cliproxy 100.99.167.18`. The answer is `100.99.167.18`.
- **Tailscale forward.** Run `$S dns doubleclick.net 100.99.167.18`. The answer is `0.0.0.0`, which proves the forward to Pi-hole.
- **IPv6.** Run `$S dns cliproxy 127.0.0.1 AAAA` and `$S dns cliproxy 100.99.167.18 AAAA`. Pi-hole answers `::` and tailscale-dns answers `NOERROR` with an empty answer.
- **End to end.** Run `$S route cliproxy /` after the LAN checks. Status `200` proves the resolved address reaches Traefik.

## Gotchas

- The wildcard comes from `dnsmasq_lines = ["address=/<domain>/192.168.0.13"]` in `${DATADIR}/pihole/pihole.toml`. There is no per-host record, so a typo in a hostname still resolves and fails later at Traefik with 404.
- `dns-block` depends on gravity lists. If `doubleclick.net` stops being blocked, check the lists before reporting a Pi-hole failure, and do not run a gravity update.
- Pi-hole binds `127.0.0.1:53` and `192.168.0.13:53` only. Querying `100.99.167.18` reaches tailscale-dns, not Pi-hole.
- Public answers differ between the two servers because Cloudflare returns several addresses. Assert `NOERROR` and a public IP, not a fixed address.
- The Pi-hole query log needs the admin password through the API. This map does not read it.
