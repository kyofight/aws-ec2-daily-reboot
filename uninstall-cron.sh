#!/usr/bin/env bash
#
# uninstall-cron.sh
#
# Removes the daily cron job installed by install-cron.sh. Matches the entry
# by its unique marker, so other crontab entries are left untouched.
#
# Usage:
#   ./uninstall-cron.sh
#
set -euo pipefail

# Must match the marker used in install-cron.sh.
MARKER="# ec2-daily-restart"

# Read current crontab (empty if none installed).
CURRENT_CRON="$(crontab -l 2>/dev/null || true)"

if [[ -z "$CURRENT_CRON" ]]; then
    echo "No crontab found for the current user. Nothing to do."
    exit 0
fi

if ! printf '%s\n' "$CURRENT_CRON" | grep -q -F "$MARKER"; then
    echo "No ec2-daily-restart cron job found. Nothing to remove."
    exit 0
fi

echo "Removing the following cron entry:"
printf '%s\n' "$CURRENT_CRON" | grep -F "$MARKER" | sed 's/^/  /'

# Build the new crontab without our marker line.
NEW_CRON="$(printf '%s\n' "$CURRENT_CRON" | grep -v -F "$MARKER" || true)"

if [[ -z "$NEW_CRON" ]]; then
    # Our entry was the only one -> remove the crontab entirely.
    crontab -r 2>/dev/null || true
    echo "Removed the last crontab entry; crontab is now empty."
else
    printf '%s\n' "$NEW_CRON" | crontab -
    echo "Cron job removed. Remaining entries kept."
fi

echo "Done. Verify with: crontab -l"
