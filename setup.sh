#!/usr/bin/env bash
# Creates the settings for the new apps from .env. Safe to run again: existing
# passwords are kept. Usage:
#   ./setup.sh             create settings, the Caddy file and the front page
#   ./setup.sh up NAME...  start these apps (folder names under services/)
set -euo pipefail
cd "$(dirname "$0")"

die() { echo "Error: $*" >&2; exit 1; }
[[ -f .env ]] || die "no .env yet. Run: cp .env.example .env   and fill it in."
set -a
# shellcheck disable=SC1091
source ./.env
set +a

[[ -n "${DOMAIN:-}" && "$DOMAIN" != example.com ]] || die "set DOMAIN in .env"
[[ -n "${VPN_IPS:-}" ]] || die "set VPN_IPS in .env, otherwise nobody could open the VPN-only apps"
[[ "${CADDY_MODE:-}" == docker || "${CADDY_MODE:-}" == host ]] || die "CADDY_MODE must be docker or host"

if [[ "${1:-}" == up ]]; then
  shift; [[ $# -gt 0 ]] || die "name at least one app, e.g. ./setup.sh up gotify"
  for app in "$@"; do
    [[ -f "services/$app/compose.yaml" ]] || die "no app called $app"
    [[ ! -f "services/$app/.env.example" || -f "services/$app/.env" ]] || die "run ./setup.sh first"
    if [[ $app == diun ]] && grep -q '^GOTIFY_TOKEN=$' services/diun/.env; then
      die "add GOTIFY_TOKEN to services/diun/.env first (create an app in Gotify)"
    fi
    if [[ $app == mail-digest ]] && grep -q '^IMAP_PASSWORD=$' services/mail-digest/.env; then
      die "add IMAP_PASSWORD to services/mail-digest/.env first"
    fi
    if [[ $app == notes-to-deck ]] && grep -qE '^NC_(URL|USER|APP_PASSWORD)=$' services/notes-to-deck/.env; then
      die "fill in services/notes-to-deck/.env first"
    fi
    docker compose --project-directory "services/$app" up -d
  done
  exit
fi

umask 077

# name:folder:container:container port:local port
APPS="
home:homer:homer:8080:8301
gotify:gotify:gotify:80:8302
rss:tt-rss:ttrss-web:80:8303
budget:actual:actual:5006:8304
n8n:n8n:n8n:5678:8305
spliit:spliit:spliit:3000:8306
photos:photoprism:photoprism:2342:8307
music:navidrome:navidrome:4533:8308
hass:home-assistant:home-assistant:8123:8309
shopping:kitchenowl:kitchenowl:8080:8310
"
for name in $VPN_ONLY; do
  [[ "$APPS" == *$'\n'"$name:"* ]] || die "unknown name in VPN_ONLY: $name"
done

fill() { # replaces @NAME@ with the value from .env, @SECRET@ with a new password
  local line key out=
  while IFS= read -r line || [[ -n "$line" ]]; do
    while [[ "$line" == *@SECRET@* ]]; do line="${line/@SECRET@/$(openssl rand -hex 24)}"; done
    for key in DOMAIN TZ SERVER_NAME SMTP_HOST SMTP_USER SMTP_PASSWORD MAIL_TO PHOTOS_PATH MUSIC_PATH URL_NEXTCLOUD; do
      line="${line//"@$key@"/"${!key:-}"}"
    done
    out+="$line"$'\n'
  done < "$1"
  printf '%s' "$out"
}

for example in services/*/.env.example; do
  target="${example%.example}"
  if [[ -f "$target" ]]; then echo "kept     $target"
  else fill "$example" > "$target"; echo "created  $target"; fi
done

if [[ ! -d services/home-assistant/config ]]; then
  cp -R services/home-assistant/config-defaults services/home-assistant/config
fi

# --- Caddy ---
mkdir -p caddy
{
  echo "# Made by setup.sh. Change .env and run it again instead of editing here."
  echo "# To put one of your own sites behind the VPN, add \"import vpn_only\" to it."
  echo "(vpn_only) {"
  echo "	@outside not remote_ip $VPN_IPS"
  echo "	respond @outside \"Only reachable through the VPN\" 403"
  echo "}"
  for app in $APPS; do
    IFS=: read -r name _ container port local_port <<< "$app"
    echo; echo "$name.$DOMAIN {"
    [[ " $VPN_ONLY " == *" $name "* ]] && echo "	import vpn_only"
    if [[ "$CADDY_MODE" == docker ]]; then echo "	reverse_proxy $container:$port"
    else echo "	reverse_proxy 127.0.0.1:$local_port"; fi
    echo "}"
  done
} > caddy/new-services.caddy
echo "created  caddy/new-services.caddy"

# --- Front page ---
card() { # name, icon, url
  [[ -n "$3" ]] || return 0
  printf '      - name: "%s"\n        icon: "%s"\n        url: "%s"\n        target: "_blank"\n' "$1" "$2" "$3"
}
group() { printf '  - name: "%s"\n    icon: "%s"\n    items:\n' "$1" "$2"; }
{
  printf -- '---\ntitle: "Home"\nsubtitle: "%s"\nheader: true\nfooter: false\ntheme: default\ncolumns: "auto"\nservices:\n' "$DOMAIN"
  group "Everyday" "fas fa-star"
  card "Nextcloud" "fas fa-cloud" "${URL_NEXTCLOUD:-}"
  [[ -n "${URL_NEXTCLOUD:-}" ]] && card "To-do board" "fas fa-table-columns" "${URL_NEXTCLOUD%/}/index.php/apps/deck/"
  [[ -n "${URL_NEXTCLOUD:-}" ]] && card "Calendar" "fas fa-calendar-days" "${URL_NEXTCLOUD%/}/index.php/apps/calendar/"
  [[ -n "${URL_NEXTCLOUD:-}" ]] && card "Notes" "fas fa-note-sticky" "${URL_NEXTCLOUD%/}/index.php/apps/notes/"
  card "Paperless" "fas fa-file-lines" "${URL_PAPERLESS:-}"
  card "Photos" "fas fa-image" "https://photos.$DOMAIN"
  card "Music" "fas fa-music" "https://music.$DOMAIN"
  card "News" "fas fa-rss" "https://rss.$DOMAIN"
  card "Shopping list" "fas fa-cart-shopping" "https://shopping.$DOMAIN"
  card "Home Assistant" "fas fa-house-signal" "https://hass.$DOMAIN"
  card "TeddyCloud" "fas fa-child" "${URL_TEDDYCLOUD:-}"
  group "Money" "fas fa-coins"
  card "Budget" "fas fa-chart-pie" "https://budget.$DOMAIN"
  card "Spliit" "fas fa-people-arrows" "https://spliit.$DOMAIN"
  group "Communication" "fas fa-comments"
  card "Matrix" "fas fa-comment-dots" "${URL_MATRIX:-}"
  card "Jitsi" "fas fa-video" "${URL_JITSI:-}"
  card "Mail" "fas fa-envelope" "${URL_MAILCOW:-}"
  card "Notifications" "fas fa-bell" "https://gotify.$DOMAIN"
  group "System" "fas fa-server"
  card "Vaultwarden" "fas fa-key" "${URL_VAULTWARDEN:-}"
  card "Workflows" "fas fa-diagram-project" "https://n8n.$DOMAIN"
  card "WireGuard" "fas fa-shield-halved" "${URL_WIREGUARD:-}"
  card "Android" "fas fa-mobile-screen" "${URL_ANDROID:-}"
  card "Duplicati" "fas fa-box-archive" "${URL_DUPLICATI:-}"
} > services/homer/config.yml
chmod 644 services/homer/config.yml caddy/new-services.caddy
echo "created  services/homer/config.yml"

for net in proxy ai; do
  docker network inspect "$net" >/dev/null 2>&1 || docker network create "$net" >/dev/null
done
echo "Done. Next: load caddy/new-services.caddy in Caddy, then ./setup.sh up gotify"
