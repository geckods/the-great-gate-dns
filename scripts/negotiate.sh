#!/usr/bin/env bash
# The Great Gate (DNS) -- DNS-level service blocking with timed unblock
# Uses AdGuard Home REST API directly (no MCP, no Python deps)
#
# Usage:
#   negotiate.sh status                    # Show blocked + unblocked services
#   negotiate.sh unblock <svc> <min> "<purpose>"  # Temp unblock with timer
#   negotiate.sh block <svc> [--force]     # Block a service (--force overrides an active timer)
#   negotiate.sh block-all                 # Block all configured services
#   negotiate.sh is-blocked <svc>          # Check if service is blocked
#   negotiate.sh check-timers             # Re-block expired timers (cron)

set -euo pipefail

# ── Config ──────────────────────────────────────────────────────────────
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SKILL_DIR="$(dirname "$SCRIPT_DIR")"
DATA_DIR="${SKILL_DIR}/data"
SERVICES_YAML="${SKILL_DIR}/templates/services.yaml"
TIMERS_FILE="${DATA_DIR}/timers.json"
UNBLOCKS_LOG="${DATA_DIR}/unblocks.jsonl"

# AdGuard Home connection
AGH_URL="${ADGUARD_URL:-http://127.0.0.1:3000}"
AGH_USER="${ADGUARD_USERNAME:-admin}"
AGH_PASS="${ADGUARD_PASSWORD:-$(grep -m1 '^ADGUARD_PASSWORD=' "$HOME/.hermes/.env" 2>/dev/null | cut -d= -f2-)}"
[ -n "$AGH_PASS" ] || { echo "ERROR: set ADGUARD_PASSWORD in ~/.hermes/.env" >&2; exit 1; }
ADGUARD_TZ="${ADGUARD_TZ:-UTC}"

# ── Helpers ─────────────────────────────────────────────────────────────
agh_curl() {
  local method="$1" endpoint="$2"
  shift 2
  curl -s -u "${AGH_USER}:${AGH_PASS}" -X "$method" \
    "${AGH_URL}/control/${endpoint}" "$@" 2>/dev/null
}

agh_get()  { agh_curl GET "$@"; }
agh_post() { agh_curl POST "$@" -H "Content-Type: application/json"; }
agh_put()  { agh_curl PUT  "$@" -H "Content-Type: application/json"; }

log()  { echo "[$(date +%H:%M:%S)] $*"; }
die()  { echo "ERROR: $*" >&2; exit 1; }

ensure_data_dir() {
  mkdir -p "$DATA_DIR"
  [ -f "$TIMERS_FILE" ] || echo '{}' > "$TIMERS_FILE"
  [ -f "$UNBLOCKS_LOG" ] || touch "$UNBLOCKS_LOG"
}

# ── Service Registry (parse YAML with grep/sed -- no Python needed) ─────
# Returns space-separated list of domain patterns for a service:
#   *.domain.com domain.com www.domain.com
get_service_domains() {
  local svc_name="$1"
  [ -f "$SERVICES_YAML" ] || die "services.yaml not found at $SERVICES_YAML"

  # Find the service block and extract domains
  # YAML format:
  #   - name: youtube
  #     domains:
  #       - youtube.com
  #       - youtu.be
  local in_service=false in_domains=false
  while IFS= read -r line; do
    if echo "$line" | grep -qP '^\s*-\s*name:\s*'"$svc_name"'\s*$'; then
      in_service=true
      continue
    fi
    if $in_service && echo "$line" | grep -qP '^\s+domains:'; then
      in_domains=true
      continue
    fi
    if $in_service && $in_domains; then
      if echo "$line" | grep -qP '^\s+-\s+'; then
        local domain
        domain=$(echo "$line" | sed -E 's/^\s+-\s+//;s/"//g')
        echo "*.${domain}"
        echo "${domain}"
        echo "www.${domain}"
      else
        # End of domains list
        break
      fi
    fi
    if $in_service && echo "$line" | grep -qP '^\s*-\s*name:'; then
      # Next service block started
      break
    fi
  done < "$SERVICES_YAML"
}

# Check if service is in AdGuard's native DB (in_adguard_db: true)
is_in_adguard_db() {
  local svc_name="$1"
  [ -f "$SERVICES_YAML" ] || return 1
  # Read only this service's entry (up to the next "- name:" line), whatever its length.
  awk -v svc="$svc_name" '
    /^[[:space:]]*-[[:space:]]*name:/ {
      s = $0
      sub(/^[[:space:]]*-[[:space:]]*name:[[:space:]]*/, "", s)
      gsub(/["[:space:]]/, "", s)
      in_svc = (s == svc)
      next
    }
    in_svc && /^[[:space:]]+in_adguard_db:[[:space:]]*true([[:space:]]|$)/ { found = 1 }
    END { exit !found }
  ' "$SERVICES_YAML"
}

# Get filter rules for a service (adblock syntax)
get_filter_rules() {
  local svc_name="$1"
  [ -f "$SERVICES_YAML" ] || return 0
  local in_service=false in_rules=false
  while IFS= read -r line; do
    if echo "$line" | grep -qP '^\s*-\s*name:\s*'"$svc_name"'\s*$'; then
      in_service=true
      continue
    fi
    if $in_service && echo "$line" | grep -qP '^\s+filter_rules:'; then
      in_rules=true
      continue
    fi
    if $in_service && $in_rules; then
      if echo "$line" | grep -qP '^\s+-\s+"?\|'; then
        echo "$line" | sed -E 's/^\s+-\s+//;s/"//g'
      else
        break
      fi
    fi
    if $in_service && echo "$line" | grep -qP '^\s*-\s*name:'; then
      break
    fi
  done < "$SERVICES_YAML"
}

# Get display name for a service
get_display_name() {
  local svc_name="$1"
  [ -f "$SERVICES_YAML" ] || echo "$svc_name"
  local name
  name=$(grep -A1 "name:.*${svc_name}" "$SERVICES_YAML" | grep "display_name:" | sed -E 's/.*display_name:\s*"?([^"]*)"?.*/\1/')
  echo "${name:-$svc_name}"
}

# List all service names from yaml
list_service_names() {
  [ -f "$SERVICES_YAML" ] || return 0
  grep -P '^\s*-\s*name:\s+' "$SERVICES_YAML" | sed -E 's/^\s*-\s*name:\s+//' | tr -d '"' | tr -d "'"
}

# ── DNS Cache Flush ─────────────────────────────────────────────────────
flush_dns() {
  # Best-effort DNS cache flush. The correct endpoint varies by AGH version.
  # If it fails, changes still propagate quickly via DNS TTL expiry.
  for endpoint in "dns/clear_cache" "dns_cache/flush" "flush_dns"; do
    if agh_post "$endpoint" -d '{}' >/dev/null 2>&1; then
      return 0
    fi
  done
  # Flush is non-critical; blocking/unblocking works regardless
  return 0
}

# ── Block a Service ─────────────────────────────────────────────────────
block_service() {
  local svc_name="${1:-}"
  local force="${2:-}"

  [ -n "$svc_name" ] || die "Usage: negotiate.sh block <service> [--force]"

  # Check for active unblock timer — fail loudly unless --force
  ensure_data_dir
  if [ -f "$TIMERS_FILE" ] && [ "$force" != "--force" ]; then
    local has_active_timer
    has_active_timer=$(python3 -c "
import json
from datetime import datetime, timezone
with open('$TIMERS_FILE') as f:
    timers = json.load(f)
if '$svc_name' in timers:
    expiry = timers['$svc_name']['unblock_time']
    if expiry.endswith('Z'):
        expiry = expiry[:-1] + '+00:00'
    remaining = (datetime.fromisoformat(expiry) - datetime.now(timezone.utc)).total_seconds()
    if remaining > 0:
        import math
        mins = math.ceil(remaining / 60)
        print(f'ACTIVE:{mins}')
    else:
        print('expired')
else:
    print('none')
" 2>/dev/null || echo "none")

    if [[ "$has_active_timer" == ACTIVE:* ]]; then
      local mins_left="${has_active_timer#ACTIVE:}"
      local display_name
      display_name=$(get_display_name "$svc_name")
      die "Cannot block $display_name — active unblock timer has ${mins_left}min remaining.
Use 'negotiate.sh block $svc_name --force' to override the timer and block immediately."
    fi
  fi

  # If --force, clear any existing timer first
  if [ "$force" = "--force" ] && [ -f "$TIMERS_FILE" ]; then
    python3 -c "
import json
with open('$TIMERS_FILE') as f:
    timers = json.load(f)
if '$svc_name' in timers:
    del timers['$svc_name']
    with open('$TIMERS_FILE', 'w') as f:
        json.dump(timers, f, indent=2)
" 2>/dev/null || true
  fi

  local domains
  domains=$(get_service_domains "$svc_name")
  [ -z "$domains" ] && die "Service '$svc_name' not found in services.yaml"

  local display_name
  display_name=$(get_display_name "$svc_name")

  # 1. AdGuard native block (if in DB)
  if is_in_adguard_db "$svc_name"; then
    local current_ids
    current_ids=$(agh_get blocked_services/get | python3 -c "import sys,json; d=json.load(sys.stdin); print(' '.join(d.get('ids',[])))" 2>/dev/null || echo "")
    local new_ids
    if [ -z "$current_ids" ]; then
      new_ids="[\"$svc_name\"]"
    else
      new_ids=$(echo "$current_ids" | python3 -c "
import sys,json
existing = sys.stdin.read().strip().split()
ids = list(set(existing + ['$svc_name']))
print(json.dumps(ids))" 2>/dev/null || echo "[\"$svc_name\"]")
    fi
    agh_put blocked_services/update -d "{\"schedule\":{\"time_zone\":\"Local\"},\"ids\":$new_ids}" >/dev/null 2>&1 || true
  fi

  # 2. Add DNS rewrites (domain -> 0.0.0.0)
  for domain in $domains; do
    agh_post rewrite/add -d "{\"domain\":\"$domain\",\"answer\":\"0.0.0.0\"}" >/dev/null 2>&1 || true
  done

  # 3. Flush DNS cache
  flush_dns

  log "Blocked $display_name ($svc_name)"
}

# ── Unblock a Service ────────────────────────────────────────────────────
unblock_service() {
  local svc_name="$1"
  local duration_min="$2"
  local purpose="$3"
  # Validate before touching AdGuard: a bad duration would otherwise fail after the
  # rewrites are gone and leave the service open with no timer.
  [[ "$duration_min" =~ ^[1-9][0-9]*$ ]] || die "Duration must be a whole number of minutes (got '$duration_min')"
  local domains
  domains=$(get_service_domains "$svc_name")
  [ -z "$domains" ] && die "Service '$svc_name' not found in services.yaml"

  local display_name
  display_name=$(get_display_name "$svc_name")

  # 1. Remove from AdGuard native blocks
  if is_in_adguard_db "$svc_name"; then
    local current_ids
    current_ids=$(agh_get blocked_services/get | python3 -c "import sys,json; d=json.load(sys.stdin); print(' '.join(d.get('ids',[])))" 2>/dev/null || echo "")
    if echo "$current_ids" | grep -qw "$svc_name"; then
      local new_ids
      new_ids=$(echo "$current_ids" | python3 -c "
import sys,json
existing = sys.stdin.read().strip().split()
ids = [x for x in existing if x != '$svc_name']
print(json.dumps(ids))" 2>/dev/null || echo "[]")
      agh_put blocked_services/update -d "{\"schedule\":{\"time_zone\":\"Local\"},\"ids\":$new_ids}" >/dev/null 2>&1 || true
    fi
  fi

  # 2. Remove DNS rewrites
  for domain in $domains; do
    agh_post rewrite/delete -d "{\"domain\":\"$domain\",\"answer\":\"0.0.0.0\"}" >/dev/null 2>&1 || true
  done

  # 3. Flush DNS cache
  flush_dns

  # 4. Set timer for auto re-block
  ensure_data_dir
  local expiry_iso
  expiry_iso=$(python3 -c "
from datetime import datetime, timedelta, timezone
dt = datetime.now(timezone.utc) + timedelta(minutes=$duration_min)
print(dt.strftime('%Y-%m-%dT%H:%M:%SZ'))")

  python3 -c "
import json, sys
with open('$TIMERS_FILE', 'r') as f:
    timers = json.load(f)
timers['$svc_name'] = {'unblock_time': '$expiry_iso', 'duration_minutes': $duration_min}
with open('$TIMERS_FILE', 'w') as f:
    json.dump(timers, f, indent=2)
"

  # 5. Log the unblock event
  local log_ts
  log_ts=$(python3 -c "
from datetime import datetime, timezone
print(datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'))")

  # json.dumps escapes quotes and backslashes in the purpose, so every line stays valid JSON
  python3 -c "
import json, sys
print(json.dumps({'timestamp': sys.argv[1], 'service': sys.argv[2], 'duration_minutes': int(sys.argv[3]),
                  'purpose': sys.argv[4]}, separators=(',', ':'), ensure_ascii=False))
" "$log_ts" "$svc_name" "$duration_min" "$purpose" >> "$UNBLOCKS_LOG"

  # Convert expiry to local time for display
  local expiry_local
  expiry_local=$(python3 -c "
from datetime import datetime, timezone, timedelta
from zoneinfo import ZoneInfo
dt = datetime.fromisoformat('${expiry_iso}'.replace('Z','+00:00'))
local_dt = dt.astimezone(ZoneInfo('$ADGUARD_TZ'))
print(local_dt.strftime('%H:%M'))")

  log "Unblocked $display_name for ${duration_min} minutes. Will re-block at $expiry_local"
}

# ── Status ───────────────────────────────────────────────────────────────
show_status() {
  ensure_data_dir

  # Get current AdGuard blocked services
  local blocked_ids
  blocked_ids=$(agh_get blocked_services/get | python3 -c "import sys,json; d=json.load(sys.stdin); print(' '.join(d.get('ids',[])))" 2>/dev/null || echo "")

  # Get current DNS rewrites pointing to 0.0.0.0
  local blocked_domains
  blocked_domains=$(agh_get rewrite/list | python3 -c "
import sys, json
rewrites = json.load(sys.stdin)
blocked = [r['domain'] for r in rewrites if r.get('answer') == '0.0.0.0' and r.get('enabled', True)]
print('\n'.join(blocked))
" 2>/dev/null || echo "")

  echo "=== Blocked Services ==="
  local found_blocked=false
  for svc_name in $(list_service_names); do
    local display_name
    display_name=$(get_display_name "$svc_name")

    # Check if this service is blocked
    local is_blocked=false block_type=""

    # Check AdGuard native
    if echo "$blocked_ids" | grep -qw "$svc_name"; then
      is_blocked=true
      block_type="AdGuard"
    fi

    # Check DNS rewrites
    local svc_domains
    svc_domains=$(get_service_domains "$svc_name")
    for domain in $svc_domains; do
      if echo "$blocked_domains" | grep -qx "$domain"; then
        is_blocked=true
        if [ -n "$block_type" ]; then
          block_type="Both"
        else
          block_type="DNS"
        fi
        break
      fi
    done

    if $is_blocked; then
      found_blocked=true
      echo "  $display_name ($block_type)"
    fi
  done

  if ! $found_blocked; then
    echo "  No services blocked."
  fi

  # Show active timers
  echo ""
  echo "=== Temporarily Unblocked ==="
  local has_timers=false
  if [ -f "$TIMERS_FILE" ]; then
    python3 -c "
import json, sys
from datetime import datetime, timezone
from zoneinfo import ZoneInfo

with open('$TIMERS_FILE') as f:
    timers = json.load(f)

local_tz = ZoneInfo('$ADGUARD_TZ')
now = datetime.now(timezone.utc)

active = []
for svc, info in timers.items():
    expiry_str = info['unblock_time']
    if expiry_str.endswith('Z'):
        expiry_str = expiry_str[:-1] + '+00:00'
    expiry = datetime.fromisoformat(expiry_str)
    remaining = (expiry - now).total_seconds()
    if remaining > 0:
        mins_left = int(remaining / 60)
        local_expiry = expiry.astimezone(local_tz).strftime('%H:%M')
        active.append(f'  {svc}: {mins_left}min left (expires {local_expiry})')

if active:
    print(chr(10).join(active))
else:
    print('  None.')
" 2>/dev/null || echo "  (timer read error)"
  else
    echo "  None."
  fi
}

# ── Check if a Service is Blocked ───────────────────────────────────────
is_blocked_check() {
  local svc_name="$1"

  # Check timer first
  ensure_data_dir
  if [ -f "$TIMERS_FILE" ]; then
    local has_active_timer
    has_active_timer=$(python3 -c "
import json
from datetime import datetime, timezone
with open('$TIMERS_FILE') as f:
    timers = json.load(f)
if '$svc_name' in timers:
    expiry = timers['$svc_name']['unblock_time']
    if expiry.endswith('Z'):
        expiry = expiry[:-1] + '+00:00'
    remaining = (datetime.fromisoformat(expiry) - datetime.now(timezone.utc)).total_seconds()
    if remaining > 0:
        print('yes')
    else:
        print('no')
else:
    print('no')
" 2>/dev/null || echo "no")
    if [ "$has_active_timer" = "yes" ]; then
      echo "UNBLOCKED (active timer)"
      return 0
    fi
  fi

  # Check DNS rewrites
  local svc_domains
  svc_domains=$(get_service_domains "$svc_name")
  if [ -z "$svc_domains" ]; then
    # Not in the registry: nothing can be blocked, so do not ask AdGuard
    echo "NOT BLOCKED"
    return 0
  fi
  local blocked_domains
  blocked_domains=$(agh_get rewrite/list | python3 -c "
import sys, json
rewrites = json.load(sys.stdin)
blocked = [r['domain'] for r in rewrites if r.get('answer') == '0.0.0.0' and r.get('enabled', True)]
print('\n'.join(blocked))
" 2>/dev/null || echo "")

  for domain in $svc_domains; do
    if echo "$blocked_domains" | grep -qx "$domain"; then
      echo "BLOCKED"
      return 0
    fi
  done

  echo "NOT BLOCKED"
}

# ── Check Timers (cron) ─────────────────────────────────────────────────
check_timers() {
  ensure_data_dir
  [ -f "$TIMERS_FILE" ] || { echo "No timers file."; return 0; }

  python3 -c "
import json, subprocess, sys
from datetime import datetime, timezone

with open('$TIMERS_FILE') as f:
    timers = json.load(f)

now = datetime.now(timezone.utc)
expired = []

for svc_name, info in timers.items():
    expiry_str = info['unblock_time']
    if expiry_str.endswith('Z'):
        expiry_str = expiry_str[:-1] + '+00:00'
    expiry = datetime.fromisoformat(expiry_str)
    if (now - expiry).total_seconds() >= 0:
        expired.append(svc_name)

if expired:
    # Re-block expired services
    for svc_name in expired:
        result = subprocess.run(
            ['$0', 'block', svc_name],
            capture_output=True, text=True, timeout=30
        )
        print(f'Re-blocked {svc_name}')

    # Remove expired timers
    for svc_name in expired:
        del timers[svc_name]

    with open('$TIMERS_FILE', 'w') as f:
        json.dump(timers, f, indent=2)
else:
    print('No expired timers.')
" 2>/dev/null
}

# ── Block All ────────────────────────────────────────────────────────────
block_all() {
  # Skip services with active unblock timers
  ensure_data_dir
  local skip_services=""
  if [ -f "$TIMERS_FILE" ]; then
    skip_services=$(python3 -c "
import json
from datetime import datetime, timezone
with open('$TIMERS_FILE') as f:
    timers = json.load(f)
now = datetime.now(timezone.utc)
active = []
for svc, info in timers.items():
    expiry = info['unblock_time']
    if expiry.endswith('Z'):
        expiry = expiry[:-1] + '+00:00'
    remaining = (datetime.fromisoformat(expiry) - now).total_seconds()
    if remaining > 0:
        active.append(svc)
print(' '.join(active))
" 2>/dev/null || echo "")
  fi

  local count=0
  for svc_name in $(list_service_names); do
    if echo " $skip_services " | grep -q " $svc_name "; then
      local display_name
      display_name=$(get_display_name "$svc_name")
      log "Skipping $display_name ($svc_name) -- active timer"
      continue
    fi
    block_service "$svc_name"
    count=$((count + 1))
  done
  log "Blocked $count services."
}

# ── Main ─────────────────────────────────────────────────────────────────
case "${1:-}" in
  status)       show_status ;;
  unblock)       [ $# -ge 4 ] || die "Usage: negotiate.sh unblock <service> <minutes> \"<purpose>\""
                 unblock_service "$2" "$3" "$4" ;;
  block)         [ $# -ge 2 ] || die "Usage: negotiate.sh block <service> [--force]"
                 block_service "$2" "${3:-}" ;;
  block-all)     block_all ;;
  is-blocked)    [ $# -ge 2 ] || die "Usage: negotiate.sh is-blocked <service>"
                 is_blocked_check "$2" ;;
  check-timers)  check_timers ;;
  *)             echo "Usage: negotiate.sh {status|unblock|block|block-all|is-blocked|check-timers}"
                 echo "  status           Show blocked + unblocked services"
                 echo "  unblock Svc Min Purpose   Temp unblock with timer"
                 echo "  block Svc [--force]  Block a service (use --force to override active timer)"
                 echo "  block-all        Block all configured services"
                 echo "  is-blocked Svc   Check if service is blocked"
                 echo "  check-timers     Re-block expired timers (cron)"
                 exit 1 ;;
esac
