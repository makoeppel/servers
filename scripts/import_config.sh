#!/usr/bin/env bash
# Collects the Docker and Caddy settings of this server for the repository.
# Usage (as root, on each server): scripts/import_config.sh SERVERNAME
# Values that look secret become CHANGE_ME and .env files keep only their
# variable names. It works line by line and misses secrets that span several lines,
# such as private keys. The repository is public: read the result before committing.
set -euo pipefail
cd "$(dirname "$0")/.."
name="${1:?server name missing, e.g. nextcloud}"
[[ "$name" =~ ^[a-zA-Z0-9_-]+$ ]] || { echo "Invalid name" >&2; exit 1; }
out="hosts/$name"; mkdir -p "$out"

mask() {
  local k='[A-Za-z0-9_.-]*(PASS|SECRET|TOKEN|KEY|SALT|CREDENTIAL|AUTH|PWD|DSN)[A-Za-z0-9_.-]*'
  sed -E \
    -e 's#(://[^:/@ ]*):[^@/ ]+@#\1:CHANGE_ME@#g' \
    -e 's/\$+2[abxy]?\$+[^[:space:]"'\'']+/CHANGE_ME/g' \
    -e "/^[^{]*\\{/ s/(${k}[\"']?[[:space:]]*[:=][[:space:]]*)(\"[^\"]*\"|'[^']*'|[^,}[:space:]]+)/\\1CHANGE_ME/Ig" \
    -e "s/^([[:space:]]*-?[[:space:]]*[\"']?${k}[\"']?[[:space:]]*[:=][[:space:]]*)[^{[:space:]].*$/\\1CHANGE_ME/I" \
    -e "s/^([[:space:]]*-[[:space:]]*)([\"'])(.*CHANGE_ME)$/\\1\\2\\3\\2/" \
    -e 's/((password|secret|token|api_key)[[:space:]]+)[^[:space:]{]+$/\1CHANGE_ME/I' "$1"
}
P=com.docker.compose.project
docker ps -aq | xargs -r docker inspect --format \
  "{{index .Config.Labels \"$P\"}}|{{index .Config.Labels \"$P.working_dir\"}}|{{index .Config.Labels \"$P.config_files\"}}" |
  sed 's/<no value>//g' | awk -F'|' '$1 != ""' | sort -u |
while IFS='|' read -r project dir files; do
  mkdir -p "$out/$project"
  IFS=, read -ra list <<< "$files"
  for f in "${list[@]}"; do [[ -f "$f" ]] && mask "$f" > "$out/$project/$(basename "$f")"; done
  for f in "$dir"/*.env "$dir/.env" "$dir/mailcow.conf"; do
    [[ -f "$f" ]] || continue
    sed -nE 's/^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)=.*/\2=/p' "$f" > "$out/$project/$(basename "$f").example"
  done
  echo "saved $out/$project"
done
if [[ -f /etc/caddy/Caddyfile ]]; then
  mask /etc/caddy/Caddyfile > "$out/Caddyfile"; echo "saved $out/Caddyfile"
fi
echo; echo "Now read every file in $out, then commit it."
