---
name: adguard-negotiator
description: "DNS-level service blocking with timed unblock negotiation. Block distracting services at the network DNS level via AdGuard Home. Unblock temporarily by stating purpose + duration. Auto-reblocks when the timer expires."
version: 1.0.0
platforms: [linux]
metadata:
  hermes:
    tags: [dns-blocking, digital-wellbeing, adguard]
---

# The Great Gate (DNS) — negotiation skill

DNS-level service blocking with a timed, negotiated exception. Services are blocked by default for
every device that resolves through your AdGuard Home instance. To get access, the user negotiates:
state a purpose, commit to a duration, confirm. The service re-blocks itself when the timer expires.

This is a **gate**, not a wall with a key under the mat — the agent holds the key, and the user has
to say what they came for. The friction is the feature.

## When this skill triggers

Load this skill when the user:
- asks to block, unblock, or check status of a distracting service (YouTube, Reddit, Instagram, …)
- mentions screen time, digital distraction, or their DNS blocker / AdGuard Home
- asks what is blocked, or what domains were blocked recently

## Negotiation protocol — ALWAYS follow this order

1. **Check the service is gated.** Run `scripts/negotiate.sh is-blocked <svc>` first. If it answers
   `NOT BLOCKED`, there is nothing to unblock (the service is not in `templates/services.yaml`, or
   its rewrites are already gone) — say so plainly. Do not run a no-op unblock and call it done, and
   do not invent a service that is not in the registry.
2. **Ask for purpose** — open-ended question: "What do you need <Service> for?" No choices.
3. **Ask for duration** — choices: "15 min", "30 min", "60 min".
4. **Confirm** — choices: "Yes, unblock", "Cancel". Question: "Unblock <Service> for <N> min to
   \"<purpose>\"?"
5. **Only after "Yes, unblock"** — run the command:
   ```
   scripts/negotiate.sh block <svc> --force && scripts/negotiate.sh unblock <svc> <min> "<purpose>"
   ```
   (`block --force` first clears any earlier timer so the new window replaces it cleanly.)

**Exception:** if the message already contains service, purpose *and* duration, skip to step 4.

**Never unblock without a purpose.** If the user does not answer the confirmation (timeout), make
no change and tell them nothing was unlocked.

**Extensions** ("unblock X for another hour") are a new request with a new timer — same steps, with
the new duration and reason.

## Verify after every unblock — do not skip

`rewrite/delete` in the AdGuard API can report success and leave the DNS rewrite in place
(see `docs/PITFALLS.md`). After the command, check state rather than trusting the exit code or the
success line (the script does not notice an unreachable or unauthorised API):

```
scripts/negotiate.sh status
curl -s -u "$ADGUARD_USERNAME:$ADGUARD_PASSWORD" "$ADGUARD_URL/control/rewrite/list"   # no 0.0.0.0 entry for this service
dig @<your-resolver> www.<domain> A +short                                              # real IPs, not 0.0.0.0
```

If rewrites survive, re-issue `rewrite/delete` for each. If the rewrites are gone but the user's
browser still errors, it is their DNS cache, not the resolver — hard-refresh / flush and wait out
the TTL.

## Commands

```bash
scripts/negotiate.sh status                  # blocked services + active unblock timers
scripts/negotiate.sh unblock <svc> <min> "<purpose>"
scripts/negotiate.sh block <svc> [--force]   # block now; refuses while a timer runs unless --force
scripts/negotiate.sh block-all               # block every service in the registry (skips active timers)
scripts/negotiate.sh is-blocked <svc>        # BLOCKED / UNBLOCKED (active timer) / NOT BLOCKED
scripts/negotiate.sh check-timers            # re-block expired timers (run from cron every minute)
```

## How blocking works

Two layers are applied together, and undone together:

1. **AdGuard native block** — for services marked `in_adguard_db: true` the script toggles the id in
   AdGuard's blocked-services list (`blocked_services/update`).
2. **DNS rewrites** — every domain in the service's list is rewritten to `0.0.0.0`, expanded to
   `*.domain`, `domain`, `www.domain` (`rewrite/add`, `rewrite/delete`).

A best-effort DNS cache flush is attempted; if the endpoint 404s it is ignored — TTLs carry the
change within seconds.

`0.0.0.0` answers with NOERROR. Filter-list rules answer as the resolver's `blocking_mode` says
(which may be NXDOMAIN), so the two can look different in a query log: `Rewrite` vs
`FilteredBlackList`.

## Timer system

- `data/timers.json` — active exceptions:
  `{"<service>": {"unblock_time": "2026-01-01T12:00:00Z", "duration_minutes": 30}}`
- `data/unblocks.jsonl` — append-only audit log of every unblock: timestamp, service, duration, purpose.
- `check-timers` re-blocks anything past its expiry, then drops the timer entry.

## Cron

Run `scripts/check-timers.sh` **every minute**. A Hermes cron job with `no_agent=true`
(script-only, silent when there is nothing to do) is the tidy way; plain system cron works too:

```
* * * * * /path/to/thegreatgate-dns/scripts/check-timers.sh
```

A re-block can land up to 59 seconds after the expiry (next tick) — expected, not a bug.

## Environment variables

`negotiate.sh` reads these from the environment. Only `ADGUARD_PASSWORD` has a fallback: if it is
unset or empty, the script uses the first `ADGUARD_PASSWORD=` line in `~/.hermes/.env`:

| Variable | Default | Meaning |
|---|---|---|
| `ADGUARD_URL` | `http://127.0.0.1:3000` | AdGuard Home admin API base URL |
| `ADGUARD_USERNAME` | `admin` | API user |
| `ADGUARD_PASSWORD` | — | API password (required) |
| `ADGUARD_TZ` | `UTC` | timezone used when displaying expiry times |

## Service registry

`templates/services.yaml` — see `docs/SERVICES.md` for the schema and how to add a service.
Permanently removing a service means deleting its entry, not just deleting the rewrites —
otherwise `block-all` puts it back. See `docs/SERVICES.md`.

## Pitfalls

Read `docs/PITFALLS.md` before you trust a status line: silent rewrite-delete failure, client DNS
cache, services missing from the registry, and the permanent-unblock procedure.

## Limits

DNS only binds devices whose resolver you control; apps and browsers with their own DoH/DoT can
walk around it. Read `docs/LIMITATIONS.md` — it is short, and it is the difference between believing
the gate is closed and knowing it is.
