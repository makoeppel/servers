#!/usr/bin/env bash
# Nightly Paperless-ngx backup: full export (documents + metadata, restorable with
# document_importer) as a dated zip to the Storage Box; keeps the newest $KEEP.
set -euo pipefail
DIR=/root/servers/paperless-ngx
DEST=/mnt/backup/paperless-ngx
KEEP=14
NAME="paperless-export-$(date +%Y-%m-%d_%H%M)"

mountpoint -q /mnt/backup || { echo "ERROR: /mnt/backup is not mounted" >&2; exit 1; }
mkdir -p "$DEST"
cd "$DIR"

# Export into ./export (mounted at /usr/src/paperless/export in the container)
docker compose exec -T webserver document_exporter ../export --zip --zip-name "$NAME" --no-progress-bar

mv "export/$NAME.zip" "$DEST/"
cp docker-compose.yml "$DEST/docker-compose.yml"

# Retention: keep newest $KEEP archives
ls -1t "$DEST"/paperless-export-*.zip 2>/dev/null | tail -n +$((KEEP + 1)) | xargs -r rm -f --

echo "Backup OK: $DEST/$NAME.zip ($(du -h "$DEST/$NAME.zip" | cut -f1))"
