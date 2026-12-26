# Pitfalls

Operational lessons from running this in anger. Most of them are about *state lying to you*.

## 1. `rewrite/delete` can succeed without deleting anything

The AdGuard Home API has been observed accepting a `rewrite/delete` call (HTTP 200, no error) and
leaving the rewrite in place. The unblock "succeeds", the timer is set, `status` shows the service
as temporarily unblocked — and the domain still answers `0.0.0.0`.

**Always verify after an unblock** rather than trusting the command's exit code:

```bash
# no rewrite left for this service's domains
curl -s -u "$ADGUARD_USERNAME:$ADGUARD_PASSWORD"      "$ADGUARD_URL/control/rewrite/list" | grep -i example.com

# the domain actually resolves to something real
dig @<your-resolver> www.example.com A +short
```

If rewrites survive: re-issue `rewrite/delete` for each of them (a second pass usually clears it),
then re-check.

The mirror image exists on the block side: `rewrite/add` is also best-effort. After `block`, check
`rewrite/list` or `dig` before believing it is closed.

## 2. A "still blocked" report may be the client's cache, not the resolver

After a real unblock, a browser that already received `0.0.0.0` will keep showing an error
(`ERR_CONNECTION_REFUSED` is the classic: it dialed 0.0.0.0) until its cache entry expires.
Hard-refresh, flush DNS, or wait out the TTL. Verify from a clean query first.

## 3. `status` lists blocked *and* temporarily unblocked — both can be true at once

If a service appears under both headings, the timer is live and the rewrite (or the native block) is
still there — that is pitfall 1, not a display bug.

## 4. Services missing from the registry have nothing to unblock

`is-blocked <svc>` → `NOT BLOCKED` means no `0.0.0.0` rewrite exists for the service's domains:
either it is not in the registry (the usual case) or it is already open. Do not run an `unblock`
for it and call it done; say plainly that it is not blocked, and offer to add it to `services.yaml`
if it is missing. `is-blocked` looks at the timers and the rewrites only, not at the native list,
and exits 0 whatever it prints.

## 5. Replace timers with `block --force` first

To extend or replace a window:

```bash
scripts/negotiate.sh block <svc> --force && scripts/negotiate.sh unblock <svc> <min> "<purpose>"
```

Without `--force`, `block` refuses when a timer is still running (exit 1, message on stderr).
Skipping the `block` and `unblock`-ing again just computes the new expiry from now — usually what
you want, but the explicit pair makes the new window unambiguous.

## 6. Permanent unblock needs the registry edit, not just the rewrites

Delete the rewrites only and the next `block-all` puts them straight back. Full procedure:
`docs/SERVICES.md` → "Removing a service permanently".

## 7. After removing a service, strip its name from everything that calls the script

A cron job prompt, another skill, a shell alias that still runs `unblock <removed-service>` now
fails with "not found". This is the quiet breakage that makes a cron run throw errors on every tick.

## 8. `block-all` skips services with active timers (by design)

If "block-all" leaves something open, that is a timer doing its job — not a failure.

## 9. Timezones in output

Expiry times printed by `status` and by `unblock` are rendered in `ADGUARD_TZ`; the timestamps
stored in `timers.json` and `unblocks.jsonl` are always UTC. Set `ADGUARD_TZ` to your timezone for
readable output; do not parse it back from the display. The `[HH:MM:SS]` prefix on the script's own
lines comes from the host's system clock and is not affected by `ADGUARD_TZ`.

## 10. The API credentials

`ADGUARD_PASSWORD` is read from the environment or, if that is unset or empty, from a plain
`ADGUARD_PASSWORD=value` line in `~/.hermes/.env` (quotes are not stripped). Never commit it, and
never let the script's output echo it (it does not). The script passes it to `curl -u`, so it is
visible in the process list to other local users while a request runs. If you keep the password in
a file, keep the file `0600`.

## 11. The script reports success without checking

`block` and `unblock` ignore API errors, and each prints its success line regardless. With AdGuard
Home down, or the credentials wrong, `status` says "No services blocked." and `is-blocked` says
`NOT BLOCKED`. When a result looks too good, check that the API answers before anything else.
