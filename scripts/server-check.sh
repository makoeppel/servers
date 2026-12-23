#!/usr/bin/env bash
# Daily report of one server to Gotify: pending Ubuntu/Debian updates, a needed
# reboot, a nearly full disk and containers that are unhealthy or keep restarting.
# It only reports and installs nothing. Settings: /etc/server-check.env
# Installed by scripts/install-server-check.sh
set -uo pipefail
. /etc/server-check.env # SERVER_NAME, GOTIFY_URL, GOTIFY_TOKEN
export LC_ALL=C DEBIAN_FRONTEND=noninteractive

problems=() details=()
apt-get update -qq >/dev/null 2>&1 || problems+=("package lists could not be updated")
list="$(apt list --upgradable 2>/dev/null | grep -v '^Listing' || true)"
total=$(grep -c . <<< "$list" || true)
security=$(grep -c -- '-security' <<< "$list" || true)
if (( total > 0 )); then
  text="$total updates"; (( security > 0 )) && text+=" ($security security)"
  problems+=("$text")
  details+=("Updates:" "$(cut -d/ -f1 <<< "$list" | head -40 | sed 's/^/  /')")
  (( total > 40 )) && details+=("  ... and $((total - 40)) more")
fi
[[ -f /var/run/reboot-required ]] && problems+=("reboot needed")

# Disks at 90 % or more
while read -r use mount; do
  problems+=("disk $mount ${use} full")
done < <(df -P -x tmpfs -x devtmpfs -x overlay -x squashfs 2>/dev/null | awk 'NR>1 && $5+0 >= 90 {print $5, $6}')

if command -v docker >/dev/null; then
  bad="$(docker ps --filter health=unhealthy --format '{{.Names}}'; docker ps --filter status=restarting --format '{{.Names}}')"
  bad="$(sort -u <<< "$bad" | grep . | paste -sd, - || true)"
  [[ -n "$bad" ]] && problems+=("containers not well: $bad")
fi

details+=("$(. /etc/os-release; echo "$PRETTY_NAME"), up $(uptime -p | sed 's/^up //')")
details+=("Disk /: $(df -h / | awk 'NR==2 {print $5 " used, " $4 " free"}')")

if (( ${#problems[@]} == 0 )); then
  title="OS: up to date"; priority=2
else
  title="OS: $(printf '%s, ' "${problems[@]}" | sed 's/, $//')"; priority=5
  (( security > 0 )) || [[ -f /var/run/reboot-required ]] && priority=7
fi
message="$(printf '%s\n' "${details[@]}")"

curl -fsS -m 30 -o /dev/null -H "X-Gotify-Key: $GOTIFY_TOKEN" \
  --form-string "title=$title" --form-string "message=$message" --form-string "priority=$priority" \
  "${GOTIFY_URL%/}/message" || { echo "could not reach Gotify" >&2; exit 1; }
echo "$SERVER_NAME: $title"
