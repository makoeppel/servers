#!/usr/bin/env bash
# Installs scripts/server-check.sh with a daily timer (04:15 Berlin time) on this server.
# Usage, as root: scripts/install-server-check.sh NAME GOTIFY_URL GOTIFY_APP_TOKEN
# The token belongs to a Gotify application, one per server (Gotify > Apps).
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Run as root" >&2; exit 1; }
name="${1:?name missing}" url="${2:?Gotify address missing}" token="${3:?app token missing}"
here="$(cd "$(dirname "$0")" && pwd)"

install -m 755 "$here/server-check.sh" /usr/local/sbin/server-check
umask 077
printf 'SERVER_NAME=%q\nGOTIFY_URL=%q\nGOTIFY_TOKEN=%q\n' "$name" "$url" "$token" > /etc/server-check.env
cat > /etc/systemd/system/server-check.service <<'EOF'
[Unit]
Description=Report updates and problems of this server to Gotify
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/server-check
Nice=10
EOF
cat > /etc/systemd/system/server-check.timer <<'EOF'
[Unit]
Description=Daily server report to Gotify

[Timer]
OnCalendar=*-*-* 04:15 Europe/Berlin
RandomizedDelaySec=5m
Persistent=true

[Install]
WantedBy=timers.target
EOF
systemctl daemon-reload
systemctl enable --now server-check.timer >/dev/null
systemctl start server-check.service
journalctl -u server-check.service -n 3 --no-pager -o cat | grep -m1 ": OS:" || true
