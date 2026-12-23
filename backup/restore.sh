#!/usr/bin/env bash
# Brings back a compose project, on this or on another server.
#   restore.sh list SERVER             projects and snapshots of that server
#   restore.sh project SERVER PROJECT  restore folder, volumes and mounts
#   restore.sh dumps SERVER DIR        only fetch the database dumps
# Options: --snapshot ID (default: latest), --box 2 (use the second Storage Box)
# Nothing that already exists is overwritten. Containers are not started.
set -euo pipefail
CONF="${BACKUP_CONF:-/etc/server-backup.env}"
STAGE="${BACKUP_STAGE:-/var/backups/server-backup}"
die() { echo "Error: $*" >&2; exit 1; }
set -a
# shellcheck disable=SC1090
source "$CONF"
set +a

SNAP=latest; BOX=1; ARGS=()
while (( $# )); do
  case "$1" in
    --snapshot) SNAP="$2"; shift 2 ;;
    --box) BOX="$2"; shift 2 ;;
    *) ARGS+=("$1"); shift ;;
  esac
done
cmd="${ARGS[0]:-}"; server="${ARGS[1]:-}"
[[ -n "$cmd" && -n "$server" ]] || { sed -n '2,8p' "$0"; exit 2; }
read -ra list <<< "$REPOS"
[[ -n "${list[BOX-1]:-}" ]] || die "there is no box $BOX in REPOS"
export RESTIC_REPOSITORY="${list[BOX-1]%/}/$server"

if [[ "$SNAP" == latest ]]; then
  SNAP="$(restic snapshots --host "$server" --latest 1 --group-by host --json |
    grep -o '"short_id":"[0-9a-f]*"' | tail -1 | cut -d'"' -f4)" || true
  [[ -n "$SNAP" ]] || die "no snapshot of $server found"
fi
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
restic restore "$SNAP:$STAGE/manifest" --target "$TMP" --quiet >/dev/null

case "$cmd" in
list)
  restic snapshots --host "$server"
  echo; echo "Compose projects in snapshot $SNAP:"
  cut -d'|' -f1,2 "$TMP/projects" | sort -u | sed 's/|/   /' ;;
dumps)
  dir="${ARGS[2]:?target folder missing}"; mkdir -p "$dir"
  restic restore "$SNAP:$STAGE/dumps" --target "$dir"; ls -lh "$dir" ;;
project)
  project="${ARGS[2]:?project name missing, see: restore.sh list $server}"
  mapfile -t rows < <(awk -F'|' -v p="$project" '$1 == p' "$TMP/projects")
  (( ${#rows[@]} )) || die "no project $project in this snapshot"
  # Folders: the project's own, its compose files, and mounted folders
  dirs=()
  for row in "${rows[@]}"; do
    IFS='|' read -r _ dir files env <<< "$row"
    dirs+=("$dir"); IFS=, read -ra f <<< "$files,$env"; dirs+=("${f[@]}")
  done
  while IFS='|' read -r p type _ src; do
    [[ "$p" == "$project" && "$type" == bind ]] && dirs+=("$src")
  done < "$TMP/mounts"
  # keep only what was saved, and drop paths inside one already in the list
  mapfile -t dirs < <(printf '%s\n' "${dirs[@]}" | awk 'NF' | sort -u | grep -Fxf "$TMP/paths" |
    awk '{ for (i in k) if (index($0, k[i] "/") == 1) next; k[++n] = $0; print }')
  # All volumes the project uses, including ones made outside of compose
  mapfile -t vols < <(awk -F'|' -v p="$project" '
    FNR == NR { if ($1 == p && $2 == "volume") used[$3] = 1; next }
    ($4 == p || $1 in used) && $2 == "local"' "$TMP/mounts" "$TMP/volumes" |
    awk -F'|' 'FNR == NR { saved[$0] = 1; next } $3 in saved' "$TMP/paths" -)

  # First check everything, then write
  for d in "${dirs[@]}"; do
    if [[ -d "$d" && -n "$(ls -A "$d")" ]] || [[ -f "$d" ]]; then die "$d already exists here. Move it away first."; fi
  done
  for v in "${vols[@]}"; do
    name="${v%%|*}"
    if docker volume inspect "$name" >/dev/null 2>&1; then die "Docker volume $name already exists here."; fi
  done
  if [[ -n "$(docker ps -aq --filter "label=com.docker.compose.project=$project")" ]]; then
    die "a compose project called $project already exists here."
  fi

  for d in "${dirs[@]}"; do
    echo "folder  $d"; mkdir -p "$(dirname "$d")"
    restic restore "$SNAP" --target / --include "$(printf '%s' "$d" | sed 's/[][*?\\]/\\&/g')" --quiet >/dev/null
  done
  for v in "${vols[@]}"; do
    IFS='|' read -r name _ mp proj short owner mode <<< "$v"
    echo "volume  $name"
    labels=(); [[ -n "$proj" ]] && labels=(--label "com.docker.compose.project=$proj" --label "com.docker.compose.volume=$short")
    docker volume create "${labels[@]}" "$name" >/dev/null
    target="$(docker volume inspect "$name" --format '{{.Mountpoint}}')"
    restic restore "$SNAP:$mp" --target "$target" --quiet >/dev/null
    if [[ -n "$owner" ]]; then chown "$owner" "$target"; chmod "$mode" "$target"; fi
  done
  IFS='|' read -r _ dir files _ <<< "${rows[0]}"
  echo; echo "Restored. Check ports and addresses in $dir, then start it with:"
  echo "  cd $dir && docker compose -p $project -f ${files//,/ -f } up -d" ;;
*) die "unknown command $cmd" ;;
esac
