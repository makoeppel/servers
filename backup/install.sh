#!/usr/bin/env bash
# Run on every server as root. Installs restic, the scripts and a nightly timer.
set -euo pipefail
cd "$(dirname "$0")"
[[ $EUID == 0 ]] || { echo "Please run as root" >&2; exit 1; }
if ! command -v restic >/dev/null; then
  if command -v apt-get >/dev/null; then apt-get update -q; apt-get install -y -q restic curl
  elif command -v dnf >/dev/null; then dnf install -y restic curl
  else echo "Install restic yourself, then run this again" >&2; exit 1; fi
fi
# The scripts need 0.17 or newer; distributions often ship an older one
version="$(restic version | awk '{print $2}')"
if [[ "$(printf '%s\n0.17.0\n' "$version" | sort -V | head -1)" != 0.17.0 ]]; then
  echo "restic $version is too old, fetching the current release"
  cp "$(command -v restic)" /usr/local/bin/restic
  /usr/local/bin/restic self-update
fi
install -m 755 backup.sh /usr/local/sbin/server-backup
install -m 755 restore.sh /usr/local/sbin/server-restore
[[ -f /etc/server-backup.env ]] || install -m 600 backup.env.example /etc/server-backup.env
[[ -f /root/.ssh/id_ed25519 ]] || { install -d -m 700 /root/.ssh; ssh-keygen -q -t ed25519 -N '' -f /root/.ssh/id_ed25519; }
cat > /etc/systemd/system/server-backup.service <<'U'
[Unit]
Description=Backup of this server to the Storage Boxes
Wants=network-online.target
After=network-online.target docker.service
[Service]
Type=oneshot
Environment=HOME=/root PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
ExecStart=/usr/local/sbin/server-backup
Nice=10
IOSchedulingClass=idle
U
cat > /etc/systemd/system/server-backup.timer <<'U'
[Unit]
Description=Nightly server backup
[Timer]
OnCalendar=*-*-* 03:00
RandomizedDelaySec=45min
Persistent=true
[Install]
WantedBy=timers.target
U
systemctl daemon-reload
cat <<'T'
Installed. Still to do:
 1. Fill in /etc/server-backup.env
 2. For each Storage Box (turn on "SSH support" in the Hetzner Console first):
      ssh-copy-id -p 23 -s uXXXXX@uXXXXX.your-storagebox.de
 3. First run by hand:   server-backup
 4. Turn on the nightly run:   systemctl enable --now server-backup.timer
T
