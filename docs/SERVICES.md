# Services

`templates/services.yaml` is the registry: the list of things the gate closes, and the domains that
constitute each one.

## Schema

```yaml
services:
  - name: reddit              # the id used on the command line
    display_name: Reddit      # what the agent and status output call it
    domains:                  # bare domains — no scheme, no path, no leading www
      - reddit.com
      - redd.it
    description: Social news aggregator
    in_adguard_db: true       # AdGuard's built-in blocked-services DB knows this id
    filter_rules:             # optional, adblock syntax, for the service's wider footprint
      - "||reddit.com^"
```

- **`domains`** — each entry expands to three DNS rewrites: `*.example.com`, `example.com`,
  `www.example.com`. If the service also uses a separate domain that matters (`youtu.be`), list it
  as its own entry.
- **`in_adguard_db`** — when `true`, `block`/`unblock` also toggles the matching id in AdGuard's
  `blocked_services` list. Use the id AdGuard knows (`GET /control/blocked_services/all` — the
  service's `id` field), which is usually the same lowercase name. When `false` or absent, only the
  DNS rewrites are used.
- **`filter_rules`** — optional. The shell script does not push them; they document the service's
  full domain footprint and are what you would paste into AdGuard's user rules if you want
  filter-list-strength blocking alongside the rewrites. Rules for most services are published at
  <https://github.com/AdguardTeam/HostlistsRegistry/tree/main/services>.

The parser is line-based (`grep`/`sed`), so keep entries in exactly this shape: `- name:` at two
spaces, `domains:` and `filter_rules:` indented four, list items indented six, and `display_name:`
on the line directly after `name:`. Put comments on their own lines: a trailing comment on a
`- name:` line or on a domain line stops the service from being found. The comments in the schema
above are for illustration only.

## Adding a service

1. Add the entry to `templates/services.yaml`.
2. `scripts/negotiate.sh block <name>` — applies it immediately.
3. `scripts/negotiate.sh status` — confirm it shows as blocked.
4. Check a domain resolves to `0.0.0.0` through your resolver.

## Removing a service permanently

Deleting the rewrites is **not enough** — the entry would be re-added by the next `block-all`.
The procedure:

1. Delete (or comment out) the service's entry in `templates/services.yaml`.
2. Remove its rewrites, once for each of the three names per domain (`*.example.com`,
   `example.com`, `www.example.com`):

   ```bash
   curl -u "$ADGUARD_USERNAME:$ADGUARD_PASSWORD" -X POST \
     -H 'Content-Type: application/json' "$ADGUARD_URL/control/rewrite/delete" \
     -d '{"domain":"example.com","answer":"0.0.0.0"}'
   ```
3. Remove any timer entry for it from `data/timers.json`.
4. Verify the domain resolves to a real address and `rewrite/list` has no entry for it.
5. **Check anything that calls the script with that name** — a cron prompt or another skill that
   still says `unblock <removed-service>` will now fail with "not found". Remove those references.

If you want to keep the ability to re-block later, prefer leaving the service in the registry and
pointing only the specific client or app at a different resolver, rather than deleting it
globally.

## Services that are not in the registry are not blocked

`negotiate.sh is-blocked <svc>` answers `NOT BLOCKED` for anything not in the registry — and there
is literally nothing to unblock for it. If a user asks for a site that is not gated, say so plainly
and offer to add it to the registry (a config change — back the file up first).
