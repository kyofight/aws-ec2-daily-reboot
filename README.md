# EC2 Daily Restart + Email New Public IP

A small Ubuntu/cron project that, once a day:

1. **Stops** a target EC2 instance
2. **Starts** it again (which assigns a new public IPv4, unless it uses an Elastic IP)
3. **Emails** the new public IPv4 address to a chosen recipient

## Files

| File                 | Purpose                                                        |
|----------------------|----------------------------------------------------------------|
| `restart-ec2.sh`     | Main script: stop → start → get new IP → send email            |
| `config.env.example` | Configuration template (copy to `config.env`)                  |
| `install-cron.sh`    | Installs the daily cron job                                    |
| `uninstall-cron.sh`  | Removes the daily cron job                                     |

---

## 1. Prerequisites

On the Ubuntu host that will run the cron job:

```bash
# AWS CLI v2
sudo apt-get update
sudo apt-get install -y unzip curl
curl "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o awscliv2.zip
unzip awscliv2.zip && sudo ./aws/install
aws --version
```

> **Note on Elastic IPs:** If the instance has an Elastic IP attached, stopping/starting will **not** change its public IP. This project is intended for instances that get a *dynamic* auto-assigned public IPv4 (the subnet must have "auto-assign public IPv4" enabled).

---

## 2. AWS credentials & permissions

The host needs AWS credentials. Two options:

- **Recommended (if this runs on an EC2 host):** attach an IAM **instance role** — no keys on disk.
- **Otherwise:** run `aws configure` for the user that owns the cron job (e.g. `ubuntu`), which writes `~/.aws/credentials`.

Attach an IAM policy with the minimum required permissions (scope the `Resource` to your instance ARN where possible):

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "ControlInstance",
      "Effect": "Allow",
      "Action": [
        "ec2:StartInstances",
        "ec2:StopInstances",
        "ec2:DescribeInstances"
      ],
      "Resource": "*"
    },
    {
      "Sid": "SendEmailViaSES",
      "Effect": "Allow",
      "Action": ["ses:SendEmail"],
      "Resource": "*"
    }
  ]
}
```

> `ec2:DescribeInstances` does not support resource-level restrictions, so it must use `"Resource": "*"`. `Start`/`Stop` can be narrowed to the specific instance ARN. Drop the SES statement if you use the SMTP method.

---

## 3. Configure

```bash
cd ec2-daily-restart
cp config.env.example config.env
chmod 600 config.env
```

Edit `config.env` and set at least:

- `INSTANCE_ID` — the instance to restart
- `AWS_REGION` — its region
- `EMAIL_TO` — recipient of the IP notification
- `EMAIL_METHOD` — `ses` or `smtp`

### Email delivery options

**Option A — Amazon SES (`EMAIL_METHOD=ses`)** — no mail server needed.

- Set `EMAIL_FROM` to a **verified** SES identity.
- If your SES account is still in the **sandbox**, the recipient (`EMAIL_TO`) must also be verified. Request production access to email arbitrary recipients.
- Verify identities in the SES console or:
  ```bash
  aws ses verify-email-identity --email-address sender@example.com --region us-east-1
  ```

**Option B — SMTP via msmtp (`EMAIL_METHOD=smtp`)** — sends directly with `msmtp`.

The script builds a complete message (headers + text body) and pipes it to
`msmtp`. It does **not** use mailutils/`mail`, which avoids body-parsing and
envelope-from issues with strict providers.

```bash
sudo apt-get install -y msmtp
```

Set `EMAIL_METHOD="smtp"` and `EMAIL_FROM` in `config.env`. Optionally set
`MSMTP_ACCOUNT` if your `~/.msmtprc` account isn't the default one.

Create `~/.msmtprc` (must be `chmod 600` and owned by the user running cron —
if you created it with `sudo` it will be owned by root and msmtp will report
"Permission denied"; fix with `sudo chown $USER:$USER ~/.msmtprc`).

**Gmail** (`from`/`user` = your Gmail, `password` = a Google App Password):

```
defaults
auth           on
tls            on
tls_trust_file /etc/ssl/certs/ca-certificates.crt
logfile        ~/.msmtp.log
auto_from      off

account        default
host           smtp.gmail.com
port           587
from           you@gmail.com
user           you@gmail.com
password       your-16-char-app-password
```

**Resend** — `user` is literally `resend`, `password` is your Resend API key
(`re_...`), and `from` **must** be an address on a domain you verified in
Resend (or `onboarding@resend.dev` for testing, which can only send to your
own Resend account email):

```
defaults
auth           on
tls            on
tls_starttls   on
tls_trust_file /etc/ssl/certs/ca-certificates.crt
logfile        ~/.msmtp.log
auto_from      off

account        resend
host           smtp.resend.com
port           587
user           resend
password       re_xxxxxxxxxxxxxxxxxxxxxxxx
from           alerts@your-verified-domain.com

account default : resend
```

Test msmtp directly (mask the API key/password in any output you share):

```bash
printf 'From: alerts@your-verified-domain.com\nTo: you@example.com\nSubject: test\nContent-Type: text/plain; charset=utf-8\n\ntest body\n' \
  | msmtp --debug -a default you@example.com
```

---

## 4. Test the script manually

Before scheduling, run it once by hand and watch the output:

```bash
./restart-ec2.sh
```

You should see timestamped log lines for each step and receive the email.
This **will** actually stop and start the instance, so run it when a brief
outage is acceptable.

---

## 5. Install the daily cron job

```bash
./install-cron.sh
```

Defaults to **03:00 server local time**. Customize the schedule:

```bash
# Run at 04:30 daily
CRON_SCHEDULE="30 4 * * *" ./install-cron.sh
```

Verify and inspect:

```bash
crontab -l                 # see the installed entry
cat restart-ec2.log        # see output from past runs
```

The installer is idempotent — re-running it updates the existing entry rather
than adding duplicates (it tags the line with a `# ec2-daily-restart` marker).

### Uninstall the cron job

```bash
./uninstall-cron.sh
```

Removes only the entry tagged with the `# ec2-daily-restart` marker, leaving
any other crontab entries untouched. Safe to run repeatedly.

### Cron gotchas

- Cron uses a minimal environment. `install-cron.sh` sets `PATH` for you; if
  your `aws` binary is elsewhere, run `command -v aws` and adjust `CRON_PATH`
  in the installer.
- Cron uses **server local time**. Check with `timedatectl`.
- If using file-based AWS credentials, they must be readable by the cron
  user (the same user that ran `crontab`).

---

## Troubleshooting

| Symptom                                   | Likely cause / fix                                                        |
|-------------------------------------------|---------------------------------------------------------------------------|
| `Config file not found`                   | You didn't copy `config.env.example` to `config.env`.                     |
| `no public IPv4 was assigned`             | Subnet auto-assign public IP is off, or instance uses only private IPs.   |
| `Could not read instance state`           | Wrong `INSTANCE_ID`/`AWS_REGION`, or missing `ec2:DescribeInstances`.     |
| SES `MessageRejected` / `Email address not verified` | Verify sender (and recipient in sandbox), or request production access. |
| Cron runs but nothing happens             | Check `restart-ec2.log`; confirm `PATH` and credentials for cron user.    |

## Exit codes

| Code | Meaning                          |
|------|----------------------------------|
| 0    | Success                          |
| 1    | Configuration / dependency error |
| 2    | AWS operation failed             |
| 3    | Email delivery failed            |
