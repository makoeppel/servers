#!/usr/bin/env bash
set -euo pipefail

# In docker-android, adb is available in the image.
adb wait-for-device

echo "[wa] Waiting for boot..."
for i in {1..240}; do
  BOOT="$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r' || true)"
  if [[ "$BOOT" == "1" ]]; then
    break
  fi
  sleep 2
done

if [[ "${BOOT:-}" != "1" ]]; then
  echo "[wa] ERROR: Emulator did not boot in time"
  exit 1
fi

if adb shell pm list packages | grep -q "com.whatsapp"; then
  echo "[wa] WhatsApp already installed"
else
  echo "[wa] Installing WhatsApp..."
  adb install -r /data/local/tmp/whatsapp.apk
fi

echo "[wa] Launching WhatsApp..."
adb shell monkey -p com.whatsapp 1 >/dev/null 2>&1 || true
