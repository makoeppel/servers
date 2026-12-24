#!/usr/bin/env bash
# Creates the settings for the new apps from .env. Safe to run again: existing
# passwords are kept. Usage:
#   ./setup.sh             create settings, the Caddy file and the front page
#                          (with CADDY_MODE=aio also loads the Caddy file)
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
case "${CADDY_MODE:-}" in
  docker|host) DEFAULT_NETWORK=proxy ;;
  aio) DEFAULT_NETWORK=nextcloud-aio ;;
  *) die "CADDY_MODE must be docker, host or aio" ;;
esac
PROXY_NETWORK="${PROXY_NETWORK:-$DEFAULT_NETWORK}"
CADDY_CONTAINER="${CADDY_CONTAINER:-nextcloud-aio-caddy}"
VPN_ONLY="${VPN_ONLY:-}"
if [[ -n "$VPN_ONLY" && -z "${VPN_IPS:-}" ]]; then
  die "set VPN_IPS in .env, otherwise nobody could open the VPN-only apps (or empty VPN_ONLY)"
fi

if [[ "${1:-}" == up ]]; then
  shift; [[ $# -gt 0 ]] || die "name at least one app, e.g. ./setup.sh up gotify"
  for app in "$@"; do
    [[ -f "services/$app/compose.yaml" ]] || die "no app called $app"
    [[ -f "services/$app/.env" ]] || die "run ./setup.sh first"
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

# name:folder:container:container port:local port:path that answers 200 when the app is up
APPS="
home:homer:homer:8080:8301:/
gotify:gotify:gotify:80:8302:/health
rss:tt-rss:ttrss-web:80:8303:/
budget:actual:actual:5006:8304:/health
n8n:n8n:n8n:5678:8305:/healthz
spliit:spliit:spliit:3000:8306:/api/health
photos:photoprism:photoprism:2342:8307:/api/v1/status
music:navidrome:navidrome:4533:8308:/ping
home-assistant:home-assistant:home-assistant:8123:8309:/manifest.json
kitchenowl:kitchenowl:kitchenowl:8080:8310:/
"
# Extra paths of an app that go to another container. name:path:container:port:local port
ROUTES="
spliit:/spliit-uploads/*:spliit-s3:8333:8311
gotify:/rss/*:gotify-rss:8080:8312
"
ALL_NAMES="$(for app in $APPS; do echo "${app%%:*}"; done | xargs)"
ENABLED="${ENABLED:-$ALL_NAMES}"
for name in $VPN_ONLY $ENABLED; do
  [[ " $ALL_NAMES " == *" $name "* ]] || die "unknown name $name in VPN_ONLY or ENABLED. Names: $ALL_NAMES"
done
on() { [[ " $ENABLED " == *" $1 "* ]]; }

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

# Every app's .env names the network Caddy is on, so that a plain
# "docker compose up" in its folder uses the right one too
for compose in services/*/compose.yaml; do
  env="$(dirname "$compose")/.env"
  touch "$env"
  if grep -q '^PROXY_NETWORK=' "$env"; then
    sed -i "s|^PROXY_NETWORK=.*|PROXY_NETWORK=$PROXY_NETWORK|" "$env"
  else
    printf '\n# Set by setup.sh: the Docker network Caddy is on\nPROXY_NETWORK=%s\n' "$PROXY_NETWORK" >> "$env"
  fi
done

if [[ ! -d services/home-assistant/config ]]; then
  cp -R services/home-assistant/config-defaults services/home-assistant/config
fi

# --- Caddy ---
# Password of the front page: Caddy keeps only a bcrypt hash, made again only if it changes
home_auth=""
if [[ -n "${HOME_PASSWORD:-}" ]]; then
  mkdir -p caddy
  sum="$(printf '%s' "${HOME_USER:-home}:$HOME_PASSWORD" | sha256sum | cut -c1-16)"
  if [[ -f caddy/.home-hash ]] && [[ "$(head -1 caddy/.home-hash)" == "$sum" ]]; then
    hash="$(sed -n 2p caddy/.home-hash)"
  else
    if command -v caddy >/dev/null; then hash="$(printf '%s' "$HOME_PASSWORD" | caddy hash-password)"
    elif [[ "$CADDY_MODE" == aio ]]; then hash="$(printf '%s' "$HOME_PASSWORD" | docker exec -i "$CADDY_CONTAINER" caddy hash-password)"
    else hash="$(printf '%s' "$HOME_PASSWORD" | docker run --rm -i caddy:2 caddy hash-password)"; fi
    [[ "$hash" == '$2'* ]] || die "could not hash HOME_PASSWORD"
    printf '%s\n%s\n' "$sum" "$hash" > caddy/.home-hash; chmod 600 caddy/.home-hash
  fi
  home_auth="$(printf '\tbasic_auth {\n\t\t%s %s\n\t}' "${HOME_USER:-home}" "$hash")"
fi
origin() { local rest="${1#*://}"; echo "${1%%://*}://${rest%%/*}"; } # https://host/x -> https://host
status_route() { # name, health path, target, "public" if the target is a public https address
  printf '\t@status_%s {\n\t\tpath /status/%s\n\t\tmethod GET HEAD\n\t}\n' "$1" "$1"
  printf '\thandle @status_%s {\n\t\trewrite * %s\n' "$1" "$2"
  if [[ "${4:-}" == public ]]; then
    printf '\t\treverse_proxy %s {\n\t\t\theader_up Host {upstream_hostport}\n\t\t}\n' "$3"
  else
    printf '\t\treverse_proxy %s\n' "$3"
  fi
  printf '\t}\n'
}
mkdir -p caddy
{
  echo "# Made by setup.sh. Change .env and run it again instead of editing here."
  if [[ -n "${VPN_IPS:-}" ]]; then
    echo "# To put one of your own sites behind the VPN, add \"import vpn_only\" to it."
    echo "(vpn_only) {"
    echo "	@outside not remote_ip $VPN_IPS"
    echo "	respond @outside \"Only reachable through the VPN\" 403"
    echo "}"
  fi
  for app in $APPS; do
    IFS=: read -r name _ container port local_port _ <<< "$app"
    on "$name" || continue
    echo
    # Nextcloud AIO's Caddy only gets port 443, so certificates come through TLS-ALPN
    if [[ "$CADDY_MODE" == aio ]]; then echo "https://$name.$DOMAIN:443 {"; else echo "$name.$DOMAIN {"; fi
    [[ " $VPN_ONLY " == *" $name "* ]] && echo "	import vpn_only"
    # the status checks of the page are covered too: the browser sends the login along
    [[ "$name" == home && -n "$home_auth" ]] && echo "$home_auth"
    target="$container:$port"; [[ "$CADDY_MODE" == host ]] && target="127.0.0.1:$local_port"
    extra=0
    # read line by line: the paths contain "*", which a plain for loop would expand
    while IFS=: read -r rname path rcontainer rport rlocal; do
      [[ -n "$rname" && "$rname" == "$name" ]] || continue
      rtarget="$rcontainer:$rport"; [[ "$CADDY_MODE" == host ]] && rtarget="127.0.0.1:$rlocal"
      printf '\thandle %s {\n\t\treverse_proxy %s\n\t}\n' "$path" "$rtarget"
      extra=1
    done <<< "$ROUTES"
    # The front page checks the apps at home.DOMAIN/status/NAME: same site, so the
    # browser needs no CORS headers. Each address reaches one fixed health path only.
    if [[ "$name" == home ]]; then
      for other in $APPS; do
        IFS=: read -r oname _ ocontainer oport olocal ohealth <<< "$other"
        [[ "$oname" != home ]] && on "$oname" || continue
        otarget="$ocontainer:$oport"; [[ "$CADDY_MODE" == host ]] && otarget="127.0.0.1:$olocal"
        status_route "$oname" "$ohealth" "$otarget"
      done
      [[ -n "${URL_NEXTCLOUD:-}" ]] && status_route nextcloud /status.php "$(origin "$URL_NEXTCLOUD")" public
      [[ -n "${URL_PAPERLESS:-}" ]] && status_route paperless /accounts/login/ "$(origin "$URL_PAPERLESS")" public
      [[ -n "${URL_PHOTOS:-}" ]] && status_route photos-ext /api/v1/status "$(origin "$URL_PHOTOS")" public
      [[ -n "${URL_VAULTWARDEN:-}" ]] && status_route vaultwarden /alive "$(origin "$URL_VAULTWARDEN")" public
      [[ -n "${URL_MATRIX:-}" ]] && status_route matrix /version "$(origin "$URL_MATRIX")" public
      [[ -n "${URL_JITSI:-}" ]] && status_route jitsi /config.js "$(origin "$URL_JITSI")" public
      [[ -n "${URL_ANDROID:-}" ]] && status_route android /vnc.html "$(origin "$URL_ANDROID")" public
      [[ -n "${URL_WIREGUARD:-}" ]] && status_route wireguard /login "$(origin "$URL_WIREGUARD")" public
      # Weather and air quality for the page: one fixed, read-only Home Assistant entity.
      # Caddy adds the token, so it never reaches the browser.
      if on home-assistant && [[ -n "${HOME_ASSISTANT_TOKEN:-}" ]]; then
        hatarget=home-assistant:8123; [[ "$CADDY_MODE" == host ]] && hatarget=127.0.0.1:8309
        printf '\t@ha_weather {\n\t\tpath /ha/weather\n\t\tmethod GET\n\t}\n'
        printf '\thandle @ha_weather {\n\t\trewrite * /api/states/sensor.homer_weather\n'
        printf '\t\treverse_proxy %s {\n\t\t\theader_up Authorization "Bearer %s"\n\t\t\theader_up -Cookie\n\t\t}\n\t}\n' "$hatarget" "$HOME_ASSISTANT_TOKEN"
      fi
      extra=1
    fi
    if (( extra )); then printf '\thandle {\n\t\treverse_proxy %s\n\t}\n' "$target"
    else echo "	reverse_proxy $target"; fi
    if [[ "$CADDY_MODE" == aio ]]; then
      printf '\ttls {\n\t\tissuer acme {\n\t\t\tdisable_http_challenge\n\t\t}\n\t}\n'
    fi
    echo "}"
  done
} > caddy/new-services.caddy
echo "created  caddy/new-services.caddy"

# --- Front page ---
card() { # name, icon, url
  [[ -n "$3" ]] || return 0
  printf '      - name: "%s"\n        icon: "%s"\n        url: "%s"\n        target: "_blank"\n' "$1" "$2" "$3"
}
status() { # status name: makes the card above show whether the app answers
  on home || return 0
  printf '        type: "Ping"\n        endpoint: "/status/%s"\n        method: "get"\n        timeout: 5000\n        updateIntervalMs: 60000\n' "$1"
}
app() { # name, icon, address name: only shown if that app is enabled
  on "$3" || return 0
  card "$1" "$2" "https://$3.$DOMAIN"
  status "$3"
}
group() { printf '  - name: "%s"\n    icon: "%s"\n    items:\n' "$1" "$2"; }
{
  printf -- '---\ntitle: "Home"\nsubtitle: "%s"\nheader: true\nfooter: false\ntheme: default\ncolumns: "auto"\n' "$DOMAIN"
  # Weather and air quality from Home Assistant (services/home-assistant/examples/homer-weather.yaml)
  if on home && on home-assistant && [[ -n "${HOME_ASSISTANT_TOKEN:-}" ]]; then
    printf 'message:\n  title: "Weather"\n  icon: "fas fa-cloud-sun"\n  content: "Loading…"\n  url: "/ha/weather"\n'
    printf '  mapping:\n    title: "attributes.title"\n    content: "attributes.content"\n  updateIntervalMs: 600000\n'
  fi
  echo "services:"
  group "Everyday" "fas fa-star"
  card "Nextcloud" "fas fa-cloud" "${URL_NEXTCLOUD:-}"
  [[ -n "${URL_NEXTCLOUD:-}" ]] && status nextcloud
  [[ -n "${URL_NEXTCLOUD:-}" ]] && card "To-do board" "fas fa-table-columns" "${URL_NEXTCLOUD%/}/index.php/apps/deck/"
  [[ -n "${URL_NEXTCLOUD:-}" ]] && card "Calendar" "fas fa-calendar-days" "${URL_NEXTCLOUD%/}/index.php/apps/calendar/"
  [[ -n "${URL_NEXTCLOUD:-}" ]] && card "Notes" "fas fa-note-sticky" "${URL_NEXTCLOUD%/}/index.php/apps/notes/"
  card "Paperless" "fas fa-file-lines" "${URL_PAPERLESS:-}"
  [[ -n "${URL_PAPERLESS:-}" ]] && status paperless
  # PhotoPrism on another server (URL_PHOTOS), or the one from this repo
  if [[ -n "${URL_PHOTOS:-}" ]]; then card "Photos" "fas fa-image" "$URL_PHOTOS"; status photos-ext
  else app "Photos" "fas fa-image" photos; fi
  app "Music" "fas fa-music" music
  app "News" "fas fa-rss" rss
  app "Shopping list" "fas fa-cart-shopping" kitchenowl
  app "Home Assistant" "fas fa-house-signal" home-assistant
  card "TeddyCloud" "fas fa-child" "${URL_TEDDYCLOUD:-}"
  group "Money" "fas fa-coins"
  app "Budget" "fas fa-chart-pie" budget
  app "Spliit" "fas fa-people-arrows" spliit
  group "Communication" "fas fa-comments"
  card "Element" "fas fa-comment-dots" "${URL_MATRIX:-}"
  [[ -n "${URL_MATRIX:-}" ]] && status matrix
  card "Jitsi" "fas fa-video" "${URL_JITSI:-}"
  [[ -n "${URL_JITSI:-}" ]] && status jitsi
  card "Mail" "fas fa-envelope" "${URL_MAILCOW:-}"
  app "Notifications" "fas fa-bell" gotify
  group "System" "fas fa-server"
  card "Vaultwarden" "fas fa-key" "${URL_VAULTWARDEN:-}"
  [[ -n "${URL_VAULTWARDEN:-}" ]] && status vaultwarden
  app "Workflows" "fas fa-diagram-project" n8n
  card "WireGuard" "fas fa-shield-halved" "${URL_WIREGUARD:-}"
  [[ -n "${URL_WIREGUARD:-}" ]] && status wireguard
  card "Android" "fas fa-mobile-screen" "${URL_ANDROID:-}"
  [[ -n "${URL_ANDROID:-}" ]] && status android
  card "Duplicati" "fas fa-box-archive" "${URL_DUPLICATI:-}"
} > services/homer/config.yml
chmod 644 services/homer/config.yml
chmod 600 caddy/new-services.caddy  # may hold the Home Assistant token
echo "created  services/homer/config.yml"

for net in "$PROXY_NETWORK" ai; do
  docker network inspect "$net" >/dev/null 2>&1 || docker network create "$net" >/dev/null
done

# --- Nextcloud AIO: load the sites into its Caddy ---
if [[ "$CADDY_MODE" == aio ]]; then
  docker inspect "$CADDY_CONTAINER" >/dev/null 2>&1 ||
    die "container $CADDY_CONTAINER not found. Enable the Caddy community container in the AIO interface first."
  target=/data/caddy-imports/new-services.txt
  docker exec "$CADDY_CONTAINER" sh -c "cp $target /tmp/new-services.old 2>/dev/null || true"
  docker cp caddy/new-services.caddy "$CADDY_CONTAINER:$target"
  # Caddy runs as its own user there; the copy keeps the root-only mode of the file
  docker exec -u 0 "$CADDY_CONTAINER" chown "$(docker exec "$CADDY_CONTAINER" id -u):$(docker exec "$CADDY_CONTAINER" id -g)" "$target"
  if ! docker exec "$CADDY_CONTAINER" caddy validate --config /Caddyfile --adapter caddyfile >/dev/null 2>&1; then
    docker exec "$CADDY_CONTAINER" sh -c "if [ -f /tmp/new-services.old ]; then cp /tmp/new-services.old $target; else rm -f $target; fi"
    die "Caddy rejected caddy/new-services.caddy, the previous version is back in place"
  fi
  docker exec "$CADDY_CONTAINER" caddy reload --config /Caddyfile --adapter caddyfile >/dev/null 2>&1 ||
    docker restart "$CADDY_CONTAINER" >/dev/null
  echo "loaded   caddy/new-services.caddy into $CADDY_CONTAINER"
  echo "Done. Next: ./setup.sh up gotify"
else
  echo "Done. Next: load caddy/new-services.caddy in Caddy, then ./setup.sh up gotify"
fi
