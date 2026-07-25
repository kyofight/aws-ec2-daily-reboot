#!/usr/bin/env bash
#
# install-cron.sh
#
# Installs (or updates) a daily cron job that runs restart-ec2.sh and appends
# output to a log file. Idempotent: re-running replaces the existing entry.
#
# Usage:
#   ./install-cron.sh                # default: run daily at 03:00
#   CRON_SCHEDULE="30 4 * * *" ./install-cron.sh   # custom schedule
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET="$SCRIPT_DIR/restart-ec2.sh"
LOG_FILE="${LOG_FILE:-$SCRIPT_DIR/restart-ec2.log}"

# Default: every day at 03:00 (server local time). Override with CRON_SCHEDULE.
CRON_SCHEDULE="${CRON_SCHEDULE:-0 3 * * *}"

# Unique marker so we can find/replace our own entry without touching others.
MARKER="# ec2-daily-restart"

if [[ ! -f "$TARGET" ]]; then
    echo "ERROR: $TARGET not found." >&2
    exit 1
fi

chmod +x "$TARGET"

# cron runs with a minimal PATH; point it explicitly at the AWS CLI location.
# Adjust if your aws binary lives elsewhere (run 'command -v aws' to check).
CRON_PATH="PATH=/usr/local/bin:/usr/bin:/bin"

CRON_LINE="$CRON_SCHEDULE $CRON_PATH $TARGET >> $LOG_FILE 2>&1 $MARKER"

# Build a new crontab: existing entries minus our marker, plus the new line.
NEW_CRON="$( (crontab -l 2>/dev/null | grep -v -F "$MARKER"; echo "$CRON_LINE") )"

printf '%s\n' "$NEW_CRON" | crontab -

echo "Installed cron job:"
echo "  $CRON_LINE"
echo
echo "Logs will be written to: $LOG_FILE"
echo "View current crontab with: crontab -l"
