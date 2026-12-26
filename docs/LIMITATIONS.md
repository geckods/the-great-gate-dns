# Limitations

An honest list. The gate is real where it binds and simply not there where it doesn't.

## DNS holds for browsers; it leaks for apps that bring their own resolver

The block is a DNS rewrite (`0.0.0.0`). Anything that does not ask your resolver — or that is
willing to ignore the answer and ask someone else — goes straight through.

- **DNS over HTTPS / DNS over TLS.** Native apps (social apps in particular) frequently send
  encrypted DNS to `dns.google` or `1.1.1.1`, or embed their own. Those queries never reach your
  AdGuard Home, so no rewrite applies.
- **Hardcoded IP addresses.** A client that connects to a known IP without a lookup has nothing to
  intercept.
- **DoH fallback on the device.** A `0.0.0.0` answer with NOERROR is, to Chrome and to Android,
  indistinguishable from "this resolver is broken" — and they may fall back to a public resolver in
  parallel. The query log shows `Rewrite` for the blocked domain while the page still loads.
- **Native apps vs browsers.** In practice: desktop and mobile browsers obey the network resolver
  (when Private DNS / Secure DNS are off); native apps often do not.

Mitigations that work, in order of how much they matter:

1. **Uninstall the native apps; use the web UI.** This removes the entire DoH/DoT bypass. It is the
   single highest-leverage step, and worth making a condition of the setup.
2. **Turn off per-device public resolvers** — Android Settings → Network → Private DNS → Off;
   Chrome → Privacy → Use secure DNS → Off.
3. **Make sure the device is actually using your resolver** — on Tailscale, the app's
   "Use Tailscale DNS" toggle must be on; on a LAN, DHCP must hand out the AdGuard address.

## DNS is one device-config away from being bypassed

A user with admin rights over their own devices can change the resolver at any time. This is a
gate, not a jail. Its purpose is the pause, not containment.

## The protocol lives in the agent, not the script

`negotiate.sh` does not ask anything. It accepts any `unblock <svc> <min> "<purpose>"` from anyone
who can run it, including an empty purpose and any duration. The purpose, duration and confirmation
steps are enforced only by the agent following `SKILL.md`. Whoever holds the AdGuard credentials or
a shell on the host can skip them.

## Coverage is exactly the domain list

If a service's domains are missing from `templates/services.yaml`, nothing happens. Subdomains are
covered by the `*.domain` rewrite; other domains the service runs on (CDNs, short-link hosts,
regional TLDs) are not, unless you list them. `filter_rules` in the registry is reference material
for that wider set — the shell script does not apply them.

## `0.0.0.0` vs NXDOMAIN

- DNS rewrites (the script's main layer) always answer NOERROR + `0.0.0.0`, whatever the resolver's
  `blocking_mode` is.
- Filter-list rules answer as the configured `blocking_mode` says, which may be NXDOMAIN.

They look different in logs (`Rewrite` vs `FilteredBlackList`) and trigger different client
behaviour. If the `0.0.0.0` fallback bites, the alternative is a filter rule using
`$dnsrewrite=NOERROR;;` (empty answer) — a change to the `block`/`unblock` functions, not included
here.

## Re-block latency

`check-timers` runs on a cron tick (one minute). A service can stay open up to 59 seconds past its
expiry. Accepted rather than fixed.

## No notification on expiry

Nothing tells you when the gate closes; you find out the next time you try the site. That is
deliberate — the closing should be silent. The only output is the "Re-blocked <svc>" line that
`check-timers` prints when it acts, and whether that reaches you depends on how cron delivers
output.

## Off-network

If the device is not using the resolver — no Tailscale, resolver settings pointing elsewhere — the
gate does not exist for it, whatever AdGuard's state says. This is why Tailscale DNS (or an
equivalent path back to the resolver) is part of the intended deployment rather than a nicety.

## The record is self-reported

The purpose stored in `data/unblocks.jsonl` is whatever was typed to get access. It can decay into
a codeword. Nothing here validates it. See `docs/CONCEPT.md`.
