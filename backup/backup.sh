#!/usr/bin/env bash
# Saves everything Docker runs on this server to both Storage Boxes.
#   backup.sh          nightly: dumps databases, nothing is stopped
#   backup.sh --final  for moving a server: stops all compose projects first,
#                      saves a clean copy and LEAVES THEM STOPPED
set -uo pipefail
CONF="${BACKUP_CONF:-/etc/server-backup.env}"
STAGE="${BACKUP_STAGE:-/var/backups/server-backup}"
FINAL=0; [[ "${1:-}" == --final ]] && FINAL=1
[[ -n "${1:-}" && $FINAL == 0 ]] && { echo "unknown option $1" >&2; exit 2; }

set -a
# shellcheck disable=SC1090
source "$CONF" || exit 1
set +a
umask 077
ERRORS=()
fail() { echo "ERROR: $*" >&2; ERRORS+=("$*"); }
finish() {
  if (( ${#ERRORS[@]} )); then
    [[ -n "${GOTIFY_URL:-}" && -n "${GOTIFY_TOKEN:-}" ]] && printf '%s\n' "${ERRORS[@]}" |
      curl -fsS -m 20 "$GOTIFY_URL/message?token=$GOTIFY_TOKEN" -F "title=Backup failed: $SERVER_NAME" \
        -F "message=<-" -F "priority=8" >/dev/null
    exit 1
  fi
  echo "Backup of $SERVER_NAME finished without errors."
  exit 0
}
if [[ -z "${SERVER_NAME:-}" || -z "${REPOS:-}" || -z "${RESTIC_PASSWORD:-}" ]]; then
  fail "SERVER_NAME, REPOS and RESTIC_PASSWORD must be set in $CONF"; finish
fi
docker info >/dev/null 2>&1 || { fail "Docker is not running"; finish; }
exec 9>"/run/server-backup.lock"; flock -n 9 || { echo "another backup is running" >&2; exit 1; }

rm -rf "$STAGE"; mkdir -p "$STAGE/dumps" "$STAGE/manifest"
P='com.docker.compose.project'

# --- What is here: used by restore.sh ---
mapfile -t ALL < <(docker ps -aq)
if (( ${#ALL[@]} )); then
  docker inspect "${ALL[@]}" --format "{{index .Config.Labels \"$P\"}}|{{index .Config.Labels \"$P.working_dir\"}}|{{index .Config.Labels \"$P.config_files\"}}|{{index .Config.Labels \"$P.environment_file\"}}" |
    sed 's/<no value>//g' | awk -F'|' '$1 != ""' | sort -u > "$STAGE/manifest/projects"
  docker inspect "${ALL[@]}" --format "{{\$p := index .Config.Labels \"$P\"}}{{range .Mounts}}{{\$p}}|{{.Type}}|{{.Name}}|{{.Source}}{{\"\n\"}}{{end}}" |
    sed 's/<no value>//g' | awk 'NF' | sort -u > "$STAGE/manifest/mounts"
else
  : > "$STAGE/manifest/projects"; : > "$STAGE/manifest/mounts"
fi
docker volume ls -q | while read -r v; do
  docker volume inspect "$v" --format "{{.Name}}|{{.Driver}}|{{.Mountpoint}}|{{index .Labels \"$P\"}}|{{index .Labels \"com.docker.compose.volume\"}}"
done | sed 's/<no value>//g' | while IFS= read -r row; do
  # owner and mode of the volume's top folder: restic does not restore those
  mp="$(cut -d'|' -f3 <<< "$row")"
  echo "$row|$(stat -c '%u:%g|%a' "$mp" 2>/dev/null || echo '|')"
done > "$STAGE/manifest/volumes"
docker ps -a --format '{{.Names}}|{{.Image}}|{{.Status}}|{{.Ports}}' > "$STAGE/manifest/containers"
crontab -l > "$STAGE/manifest/crontab" 2>/dev/null

# --- Database dumps ---
while read -r id name; do
  file="$STAGE/dumps/$name.sql"
  # shellcheck disable=SC2016 # the variables are read inside the container
  if docker exec "$id" sh -c 'command -v pg_dumpall && pg_isready -q' >/dev/null 2>&1; then
    docker exec "$id" sh -c 'pg_dumpall --clean --if-exists -U "${POSTGRES_USER:-postgres}"' > "$file" ||
      fail "Postgres dump of $name failed"
  elif docker exec "$id" sh -c 'command -v mariadbd || command -v mysqld' >/dev/null 2>&1; then
    docker exec "$id" sh -c '
      pw="${MARIADB_ROOT_PASSWORD:-$MYSQL_ROOT_PASSWORD}"
      f="${MARIADB_ROOT_PASSWORD_FILE:-$MYSQL_ROOT_PASSWORD_FILE}"
      [ -z "$pw" ] && [ -n "$f" ] && pw="$(cat "$f")"
      dump=mariadb-dump; command -v $dump >/dev/null || dump=mysqldump
      export MYSQL_PWD="$pw"
      exec $dump -uroot --all-databases --single-transaction --quick --routines --events' > "$file" ||
      fail "MariaDB dump of $name failed"
  else continue; fi
  [[ -s "$file" ]] || fail "dump of $name is empty"
  echo "dumped $name ($(du -h "$file" | cut -f1))"
done < <(docker ps --format '{{.ID}} {{.Names}}')

if (( FINAL )); then
  other="$(docker ps --format "{{.Names}}|{{.Label \"$P\"}}" | awk -F'|' '$2 == "" {print $1}')"
  if [[ -n "$other" ]]; then
    fail "these containers were not started by compose, stop them yourself first: ${other//$'\n'/ }"; finish
  fi
  (( ${#ERRORS[@]} )) && finish
  mapfile -t RUNNING < <(docker ps -q)
  if (( ${#RUNNING[@]} )); then
    docker stop -t 60 "${RUNNING[@]}" >/dev/null || { fail "could not stop all containers"; finish; }
  fi
  echo "All containers are stopped and stay stopped."
fi

# --- What to save ---
PATHS=("$STAGE")
add() {
  case "$1" in
    # part of every system, nothing to save
    ''|/dev|/dev/*|/proc|/proc/*|/sys|/sys/*|/run|/run/*|/var/run|/var/run/*|/etc/localtime|/etc/timezone|/lib/modules) return ;;
    /|/etc|/usr|/var|/var/lib|/var/lib/docker|/tmp|/home|/root|/opt|/srv|/mnt|/media)
      echo "SKIPPED $1: too broad. Add the folders you need to EXTRA_PATHS" >&2; return ;;
  esac
  [[ -e "$1" && ! -S "$1" ]] || return
  local fs; fs="$(stat -f -c %T "$1" 2>/dev/null)"
  case "$fs" in
    cifs|smb*|nfs*|fuse*) echo "SKIPPED $1: network folder ($fs), not saved by this backup" >&2; return ;;
  esac
  PATHS+=("$1")
}
while IFS='|' read -r _ dir _ _; do
  if [[ "$dir" =~ ^/(root|home|opt|srv|home/[^/]+)$ ]]; then
    # compose file lies directly in a shared folder: save the files, not the whole folder
    for f in "$dir"/{compose,docker-compose}*.y*ml "$dir/.env"; do add "$f"; done
  else add "$dir"; fi
done < "$STAGE/manifest/projects"
while IFS='|' read -r _ _ files env; do
  IFS=, read -ra list <<< "$files,$env"; for f in "${list[@]}"; do add "$f"; done
done < "$STAGE/manifest/projects"
while IFS='|' read -r _ type _ src; do [[ "$type" == bind ]] && add "$src"; done < "$STAGE/manifest/mounts"
while IFS='|' read -r name driver mp _; do
  # volumes labelled server-backup=skip hold data that can be downloaded again
  [[ "$(docker volume inspect "$name" --format '{{index .Labels "server-backup"}}')" == skip ]] && continue
  [[ "$driver" == local ]] && add "$mp"
done < "$STAGE/manifest/volumes"
for p in ${EXTRA_PATHS:-}; do add "$p"; done
printf '%s\n' "${PATHS[@]}" | sort -u > "$STAGE/manifest/paths"

TAG=nightly; (( FINAL )) && TAG=final
for repo in $REPOS; do
  export RESTIC_REPOSITORY="${repo%/}/$SERVER_NAME"
  echo "== $RESTIC_REPOSITORY"
  # exit code 10: the repository does not exist yet
  restic cat config >/dev/null 2>&1; rc=$?
  if [[ $rc == 10 ]]; then restic init || { fail "cannot create $RESTIC_REPOSITORY"; continue; }
  elif [[ $rc != 0 ]]; then fail "cannot open $RESTIC_REPOSITORY (code $rc)"; continue; fi
  # exit code 3: a file could not be read. In --final mode that is an error.
  restic backup --host "$SERVER_NAME" --tag "$TAG" --one-file-system --exclude-caches \
    --files-from-verbatim "$STAGE/manifest/paths"; rc=$?
  if [[ $rc == 3 && $FINAL == 0 ]]; then echo "some files changed or vanished while reading"
  elif [[ $rc != 0 ]]; then fail "backup to $RESTIC_REPOSITORY failed (code $rc)"; continue; fi
  if (( ! FINAL )); then
    restic forget --host "$SERVER_NAME" --group-by host --keep-daily 7 --keep-weekly 4 --keep-monthly 6 \
      --keep-tag final --prune --quiet || fail "cleanup in $RESTIC_REPOSITORY failed"
  fi
  if (( FINAL )) || [[ "$(date +%u)" == 7 ]]; then
    restic check --read-data-subset=5% --quiet || fail "check of $RESTIC_REPOSITORY found problems"
  fi
done
finish
