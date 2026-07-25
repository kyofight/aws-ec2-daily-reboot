#!/usr/bin/env bash
#
# restart-ec2.sh
#
# Stops an EC2 instance, starts it again, then emails the new public IPv4
# address to a configured recipient.
#
# Designed to be run non-interactively from cron on an Ubuntu host.
#
# Exit codes:
#   0  success
#   1  configuration / dependency error
#   2  AWS operation failed
#   3  email delivery failed
#
set -euo pipefail

# ---------------------------------------------------------------------------
# Locate and load configuration
# ---------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Allow overriding the config location via CONFIG_FILE env var.
CONFIG_FILE="${CONFIG_FILE:-$SCRIPT_DIR/config.env}"

log() {
    # Timestamped log line to stdout (cron captures this to the log file).
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S%z')" "$*"
}

die() {
    local code="$1"; shift
    log "ERROR: $*"
    exit "$code"
}

if [[ ! -f "$CONFIG_FILE" ]]; then
    die 1 "Config file not found: $CONFIG_FILE (copy config.env.example to config.env)"
fi

# shellcheck source=/dev/null
source "$CONFIG_FILE"

# ---------------------------------------------------------------------------
# Validate required configuration
# ---------------------------------------------------------------------------
: "${INSTANCE_ID:?INSTANCE_ID must be set in config.env}"
: "${AWS_REGION:?AWS_REGION must be set in config.env}"
: "${EMAIL_TO:?EMAIL_TO must be set in config.env}"
: "${EMAIL_METHOD:?EMAIL_METHOD must be set in config.env (ses or smtp)}"

# Sensible defaults
EMAIL_SUBJECT="${EMAIL_SUBJECT:-[EC2] New public IP for $INSTANCE_ID}"
WAIT_TIMEOUT="${WAIT_TIMEOUT:-300}"   # not directly used by aws wait, kept for clarity
export AWS_REGION
export AWS_DEFAULT_REGION="$AWS_REGION"

# ---------------------------------------------------------------------------
# Dependency checks
# ---------------------------------------------------------------------------
command -v aws >/dev/null 2>&1 || die 1 "aws CLI not found. Install it: https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html"

# ---------------------------------------------------------------------------
# EC2 helpers
# ---------------------------------------------------------------------------
ec2_state() {
    aws ec2 describe-instances \
        --instance-ids "$INSTANCE_ID" \
        --query 'Reservations[0].Instances[0].State.Name' \
        --output text
}

ec2_public_ip() {
    aws ec2 describe-instances \
        --instance-ids "$INSTANCE_ID" \
        --query 'Reservations[0].Instances[0].PublicIpAddress' \
        --output text
}

# ---------------------------------------------------------------------------
# Stop -> wait -> start -> wait
# ---------------------------------------------------------------------------
log "Starting daily restart for instance $INSTANCE_ID in $AWS_REGION"

current_state="$(ec2_state)" || die 2 "Could not read instance state. Check credentials/permissions/instance id."
log "Current state: $current_state"

if [[ "$current_state" != "stopped" ]]; then
    log "Stopping instance..."
    aws ec2 stop-instances --instance-ids "$INSTANCE_ID" >/dev/null \
        || die 2 "stop-instances call failed"
    log "Waiting for instance to reach 'stopped'..."
    aws ec2 wait instance-stopped --instance-ids "$INSTANCE_ID" \
        || die 2 "Timed out waiting for instance to stop"
    log "Instance stopped."
else
    log "Instance already stopped, skipping stop step."
fi

log "Starting instance..."
aws ec2 start-instances --instance-ids "$INSTANCE_ID" >/dev/null \
    || die 2 "start-instances call failed"
log "Waiting for instance to reach 'running'..."
aws ec2 wait instance-running --instance-ids "$INSTANCE_ID" \
    || die 2 "Timed out waiting for instance to start"
log "Instance running."

# A public IP is assigned when the instance enters 'running', but it can take
# a moment to appear in the API. Poll briefly.
PUBLIC_IP=""
for attempt in $(seq 1 12); do
    PUBLIC_IP="$(ec2_public_ip)"
    if [[ -n "$PUBLIC_IP" && "$PUBLIC_IP" != "None" ]]; then
        break
    fi
    log "Public IP not available yet (attempt $attempt/12), retrying in 5s..."
    sleep 5
done

if [[ -z "$PUBLIC_IP" || "$PUBLIC_IP" == "None" ]]; then
    die 2 "Instance is running but no public IPv4 was assigned. Is auto-assign public IP enabled on its subnet?"
fi

log "New public IPv4: $PUBLIC_IP"

# ---------------------------------------------------------------------------
# Compose and send email
# ---------------------------------------------------------------------------
EMAIL_BODY="$(cat <<EOF
The EC2 instance was restarted by the daily cron job.

Instance ID : $INSTANCE_ID
Region      : $AWS_REGION
New IPv4     : $PUBLIC_IP
Time        : $(date '+%Y-%m-%d %H:%M:%S%z')
Host        : $(hostname -f 2>/dev/null || hostname)
EOF
)"

send_via_ses() {
    : "${EMAIL_FROM:?EMAIL_FROM must be set in config.env when EMAIL_METHOD=ses}"
    log "Sending email via Amazon SES to $EMAIL_TO ..."
    aws ses send-email \
        --region "${SES_REGION:-$AWS_REGION}" \
        --from "$EMAIL_FROM" \
        --destination "ToAddresses=$EMAIL_TO" \
        --message "Subject={Data=\"$EMAIL_SUBJECT\",Charset=utf8},Body={Text={Data=\"$EMAIL_BODY\",Charset=utf8}}" \
        >/dev/null \
        || return 1
}

send_via_smtp() {
    # Uses the local `mail` command (bsd-mailx / mailutils) which should be
    # configured with an MTA or msmtp. See README for setup.
    command -v mail >/dev/null 2>&1 || die 1 "'mail' command not found. Install mailutils or set EMAIL_METHOD=ses."
    log "Sending email via local mail command to $EMAIL_TO ..."
    printf '%s\n' "$EMAIL_BODY" | mail -s "$EMAIL_SUBJECT" "$EMAIL_TO" || return 1
}

case "$EMAIL_METHOD" in
    ses)
        send_via_ses  || die 3 "Failed to send email via SES"
        ;;
    smtp)
        send_via_smtp || die 3 "Failed to send email via SMTP/mail"
        ;;
    *)
        die 1 "Unknown EMAIL_METHOD '$EMAIL_METHOD' (expected 'ses' or 'smtp')"
        ;;
esac

log "Email sent successfully. Done."
