# The Great Gate — DNS

**A DNS-level access gate with a negotiated, time-boxed exception.**

Blocking a distracting service for every device on your network is the easy half. The hard half is
this: when the impulse arrives, you should have to *say what you came for*, commit to a number of
minutes, and have the gate close itself when those minutes are up — without relying on willpower at
the moment of weakness, and without being able to quietly wave yourself through.

This repository is that half, as it actually runs in one person's home network:

- `scripts/negotiate.sh` — owns the block state in AdGuard Home (DNS rewrites + native blocked
  services) and the timers; one shell script, no Python dependencies beyond the stdlib.
- `scripts/check-timers.sh` — the cron tick that re-blocks expired services.
- `SKILL.md` — the Hermes skill that makes an agent the gatekeeper: it asks for a purpose and a
  duration, reads the answer back, and only then calls the script.
- `templates/services.yaml` — the registry of what is gated.
- `docs/` — concept, architecture, services, limitations, operational pitfalls.

## Intended deployment

The system is meant to be used with a **Hermes** agent (https://hermes-agent.nousresearch.com)
linked to an **AdGuard Home** instance that manages DNS for your devices — typically reachable over
**Tailscale**.

```
   you  ──►  Hermes agent  ──  "what do you need it for?  how long?  confirm?"
                   │
                   │  scripts/negotiate.sh unblock reddit 30 "check a bike repair thread"
                   ▼
            AdGuard Home admin API
              rewrite/delete · blocked_services/update · cache clear
                   │
                   ▼
   your devices  ◄── DNS: real IP for 30 min … then 0.0.0.0 again
                   ▲
                   │  cron every minute: check-timers → rewrite/add 0.0.0.0
```

- **AdGuard Home** — the resolver the devices use. Must expose its admin API (`/control/*`).
- **Tailscale** (recommended) — put the AdGuard host on your tailnet and point the tailnet's DNS
  settings at its tailnet address. Then the gate applies off the home LAN too, not only on Wi-Fi.
  Without that step, blocking only binds while a device is using that resolver.
- **Hermes Agent** — loads `SKILL.md` and holds the conversation; relies on the agent's structured
  question tool (`clarify`) for the purpose / duration / confirm steps.
- **bash, curl, GNU grep** (the registry parser uses `grep -P`), **python3** 3.9 or later (stdlib
  only; `zoneinfo` needs 3.9), and cron (the Hermes cron is convenient; plain cron is fine).

## Layout

```
.
├── .gitignore                   keeps data/, logs and backups out of git
├── SKILL.md                     the agent-facing protocol (Hermes skill)
├── scripts/
│   ├── negotiate.sh             status · unblock · block · block-all · is-blocked · check-timers
│   └── check-timers.sh          cron entry point (silent when nothing expired)
├── templates/
│   └── services.yaml            the registry of gated services
├── docs/
│   ├── CONCEPT.md               why a gate you have to talk your way through
│   ├── ARCHITECTURE.md          components, data flow, state files
│   ├── SERVICES.md              registry schema, domain expansion, adding/removing a service
│   ├── LIMITATIONS.md           what DNS does not bind (DoH/DoT, native apps, off-network)
│   └── PITFALLS.md              operational lessons: silent failures, stale caches, edge cases
└── LICENSE                      MIT
```

The repository root *is* a Hermes skill, so installing it is a clone into the skills directory —
`SKILL.md`, `scripts/` and `templates/` sit where Hermes expects them.

## Install

```bash
# 1. Put the repo in the Hermes skills tree (any category folder works)
git clone <this repo> ~/.hermes/skills/smart-home/thegreatgate-dns

# 2. Credentials for the AdGuard Home admin API
export ADGUARD_URL=http://<adguard-host>:3000
export ADGUARD_USERNAME=<api-user>
export ADGUARD_PASSWORD=<password>          # or put ADGUARD_PASSWORD=... in ~/.hermes/.env
export ADGUARD_TZ=UTC                       # or your timezone, only affects displayed expiry times

# 3. Edit the registry: who is gated, which domains
$EDITOR templates/services.yaml

# 4. Block everything in the registry to start from closed
scripts/negotiate.sh block-all
scripts/negotiate.sh status

# 5. Every minute: re-block anything past its timer
#    Hermes cron (script-only job, no LLM):
#      command: scripts/check-timers.sh     schedule: every 1m
#    or system cron:
#      * * * * * /path/to/thegreatgate-dns/scripts/check-timers.sh
```

## Usage

```
> unblock reddit for 30 minutes to check a bike repair thread

  Unblock Reddit for 30 min to "check a bike repair thread"?   [Yes, unblock] [Cancel]

> Yes, unblock

  Unblocked Reddit for 30 minutes. Will re-block at 12:30.
```

```bash
scripts/negotiate.sh status                # what is blocked, what is temporarily open
scripts/negotiate.sh unblock reddit 30 "check a bike repair thread"
scripts/negotiate.sh is-blocked reddit     # BLOCKED · UNBLOCKED (active timer) · NOT BLOCKED
scripts/negotiate.sh block reddit --force  # close it now, overriding an active timer
scripts/negotiate.sh block-all             # close everything (skips services with active timers)
scripts/negotiate.sh check-timers          # what cron runs
```

State lives in `data/` (gitignored):

- `timers.json` — active exceptions with their expiry
- `unblocks.jsonl` — every unblock ever granted: timestamp, service, duration, purpose

## Why require a purpose?

A block you can disable in one click is a reminder, not a gate. Here the only way in is a
conversation: the agent asks what you need it for and for how long, reads the answer back for a
yes/no, and only then calls the script. The reason is written down with the duration, so the record
of what you asked for exists even if you choose not to look at it.

The honest weak point: a declaration field decays. In months of live use the purposes collapsed
into a handful of code words — the same phrase, for the same site, over and over. The pause is
still worth having; the *quality* of the stated purpose is not something this system can enforce.
See `docs/CONCEPT.md`.

## Status

This is the live implementation extracted from a working setup, not a design sketch. The parts that
are real: the script, the timers, the cron tick, the skill protocol. The parts that are not solved:
DNS is not a hard wall for apps that bring their own resolvers, and a user who can type any reason
can still get through the gate. `docs/LIMITATIONS.md` lists what it does not bind.

## License

MIT — see `LICENSE`.
