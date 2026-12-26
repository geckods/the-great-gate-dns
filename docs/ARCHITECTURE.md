# Architecture

Four pieces, one state file, one log.

```
 ┌─────────────────────────┐
 │ Hermes agent            │   SKILL.md — the negotiation protocol
 │  purpose? duration?     │
 │  confirm?               │
 └───────────┬─────────────┘
             │ exec
 ┌───────────▼─────────────┐        ┌──────────────────────────┐
 │ scripts/negotiate.sh    │───────►│ AdGuard Home admin API    │
 │  block · unblock ·      │◄───────│  /control/rewrite/*       │
 │  status · is-blocked    │        │  /control/blocked_services│
 └───────────┬─────────────┘        │  /control/dns/clear_cache │
             │ writes               └───────────┬──────────────┘
 ┌───────────▼─────────────┐                    │ answers DNS for
 │ data/timers.json        │                    ▼
 │ data/unblocks.jsonl     │        ┌──────────────────────────┐
 └───────────▲─────────────┘        │ devices (LAN, tailnet)    │
             │ reads                └──────────────────────────┘
 ┌───────────┴─────────────┐
 │ cron every minute       │  scripts/check-timers.sh
 │ → negotiate.sh check-timers → re-block expired → drop timer
 └─────────────────────────┘
```

## Components

### `scripts/negotiate.sh`

The whole state machine in one file (bash + inline python3 for JSON handling). Subcommands:

| Command | Does |
|---|---|
| `status` | Lists services that are blocked (native, DNS, or both) and services with an active timer, with minutes remaining and local expiry time |
| `unblock <svc> <min> "<purpose>"` | `<min>` must be a whole number of minutes. Removes the native block (if `in_adguard_db: true`) and the DNS rewrites, flushes the cache, records a timer, appends to the log |
| `block <svc> [--force]` | Adds the native block (if `in_adguard_db: true`) and the DNS rewrites, flushes the cache. If the service has a live timer it refuses (exit 1, message on stderr) unless `--force`, which also deletes the timer entry |
| `block-all` | `block` for every service in the registry, skipping ones with a live timer |
| `is-blocked <svc>` | `BLOCKED` / `UNBLOCKED (active timer)` / `NOT BLOCKED` |
| `check-timers` | Re-blocks every service whose timer has expired and removes the entry |

Config comes from the environment (`ADGUARD_URL`, `ADGUARD_USERNAME`, `ADGUARD_PASSWORD`,
`ADGUARD_TZ`). If `ADGUARD_PASSWORD` is unset or empty, it is read from `~/.hermes/.env` — the
Hermes convention; the environment wins when both are set. The script exits with an error if
neither has it.

### What "block" actually does

For a service named in `templates/services.yaml`:

1. If `in_adguard_db: true` — add/remove its id in AdGuard's native blocked-services list
   (`GET blocked_services/get`, then `PUT blocked_services/update` with the full id list).
2. For every domain listed — add/remove DNS rewrites answering `0.0.0.0`. Each domain is expanded
   to three names: `*.domain`, `domain`, `www.domain`.
3. Flush the DNS cache (best effort; the endpoint differs across AdGuard Home versions, and a 404
   is harmless — TTLs carry the change).

`filter_rules` in the registry are reference material (adblock syntax for the service's wider
footprint); the shell script blocks by rewrite. If you want the filter rules applied too, add them
to AdGuard's user rules yourself — the script does not push them.

### `scripts/check-timers.sh`

One-liner that runs `negotiate.sh check-timers` and hides the "No expired" line, so cron is silent
unless something actually happened. It always exits 0. Run it every minute.

### `SKILL.md`

The Hermes skill: when to load, the negotiation order (purpose → duration → confirm), the commands,
the verification step, the env vars, and pointers to the docs. It is the file the agent loads for
the conversation.

### `templates/services.yaml`

The registry — who is gated. Schema and editing rules in `docs/SERVICES.md`.

## State files (`data/`, gitignored)

`timers.json` — the live exceptions:

```json
{
  "reddit": {"unblock_time": "2026-01-01T12:30:00Z", "duration_minutes": 30}
}
```

Times are UTC ISO-8601 with `Z`. Expiry is the only thing `check-timers` looks at; an entry past
its expiry is re-blocked and removed. Deleting the file is safe in the sense that it is recreated
empty, but any service that is open at the time loses its timer and stays open until the next
`block` or `block-all`.

`unblocks.jsonl` — append-only audit log, one JSON object per line:

```json
{"timestamp":"2026-01-01T12:00:00Z","service":"reddit","duration_minutes":30,"purpose":"check a bike repair thread"}
```

This is the interesting file. It is where you find out whether the reasons people type are still
reasons.

## Ordering and failure notes

- **`block --force` before `unblock`** when replacing a timer. `unblock` computes the new expiry
  from now and overwrites the old entry either way; the explicit pair makes the replacement
  unambiguous.
- **`unblock` does not fail when a rewrite is already absent**, and the AdGuard rewrite-delete API
  has been seen to return success without deleting anything. Always verify — `docs/PITFALLS.md`.
- A re-block lands on the next cron tick: up to 59 seconds after expiry. Expected.
- The script does not detect an unreachable or unauthorised AdGuard Home. Its API calls ignore
  failures, so `block` and `unblock` still print their success line and `unblock` still writes a
  timer, `status` prints "No services blocked." and `is-blocked` prints `NOT BLOCKED`. Check the API
  is up and the credentials are right before diagnosing "it didn't work".
- `check-timers` prints "Re-blocked <svc>" and drops the timer after it runs `block`, whether or not
  that `block` reached AdGuard.

## Deploying on Tailscale

AdGuard Home on a host in your tailnet; the tailnet DNS admin setting points at that host's
tailnet address (and at a fallback if you want one). Then a phone on cellular still resolves through
the gate. Without this, the gate is a LAN-only condition.

Clients that need attention on the device side: Android's Private DNS (DoT) and Chrome's Secure DNS
(DoH) override the network resolver when set to a public provider; Tailscale's "Use Tailscale DNS"
toggle must be on. See `docs/LIMITATIONS.md`.
