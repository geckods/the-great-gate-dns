#!/usr/bin/env bash
# The Great Gate (DNS) -- re-block expired services.
# Run every minute from cron (a Hermes cron script-only job, or system cron).
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
exec "$here/negotiate.sh" check-timers 2>&1 | grep -v "^No expired" || true
