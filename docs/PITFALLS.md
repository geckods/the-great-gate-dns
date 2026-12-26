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

If a service appears under both headings, the timer is live and the rewrite is still there — that is
pitfall 1, not a display bug.

## 4. Services missing from the registry have nothing to unblock

`is-blocked <svc>` → `NOT BLOCKED` means the site was never gated. Do not run an `unblock` for it
and call it done; say plainly that it is not blocked, and offer to add it to `services.yaml`.

## 5. Replace timers with `block --force` first

To extend or replace a window:

```bash
scripts/negotiate.sh block <svc> --force && scripts/negotiate.sh unblock <svc> <min> "<purpose>"
```

Without `--force`, `block` refuses when a timer is still running. Doing nothing and `unblock`-ing
again just computes the new expiry from now — usually what you want, but the explicit pair makes the
new window unambiguous.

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
readable output; do not parse it back from the display.

## 10. The API credentials

`ADGUARD_PASSWORD` is read from the environment or from `~/.hermes/.env`. Never commit it, and never
let the script's output echo it (it does not). If you keep the password in a file, keep the file
`0600`.
