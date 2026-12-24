# Servers

Everything that runs on my server, as Docker Compose projects behind Caddy.
**This repository is public.** Passwords live in `.env` files, which git ignores.

| Folder | What it is |
|---|---|
| `services/` | One folder per app |
| `setup.sh` | Creates passwords, the Caddy file and the front page from `.env` |
| `backup/` | Nightly backup to both Storage Boxes, and restore on any server |
| `hosts/` | Settings of the existing servers, made by `scripts/import_config.sh` |
| `duplicati/` | The earlier backup. Keep it until a restore from `backup/` has worked |
| [MIGRATION.md](MIGRATION.md) | Moving all servers onto one |

## Apps

| Address | App | For | VPN only |
|---|---|---|---|
| home | Homer | Front page | yes |
| budget | Actual Budget | Bank accounts and spending | yes |
| n8n | n8n | Mail workflows | yes |
| rss | Tiny Tiny RSS | News, kept for 14 days | yes |
| photos | PhotoPrism | Photos | yes |
| music | Navidrome | Music streaming | yes |
| home-assistant | Home Assistant | Smart home, weather, air quality, Meshtastic | yes |
| gotify | Gotify | Push messages | no |
| spliit | Spliit | Shared expenses | no |
| kitchenowl | KitchenOwl | Shared shopping list and recipes | no |
| – | Mail digest | Morning summary of pull requests, newsletters and RSS, local model | – |
| – | Diun | Mail and push when an image has an update | – |
| Nextcloud | Deck | Kanban board | as Nextcloud |
| Nextcloud | Notes | Notes; `#todo` puts a note on the board | as Nextcloud |
| Nextcloud | Calendar | Calendar, syncs with iOS | as Nextcloud |

## Running now

On the Nextcloud server, behind the Caddy of Nextcloud AIO (`CADDY_MODE=aio`), without VPN
for now (`VPN_ONLY` is empty):

| Address | App |
|---|---|
| home.koeppel123.de | Homer |
| gotify.koeppel123.de | Gotify |
| n8n.koeppel123.de | n8n |
| kitchenowl.koeppel123.de | KitchenOwl |
| rss.koeppel123.de | Tiny Tiny RSS |
| spliit.koeppel123.de | Spliit |
| budget.koeppel123.de | Actual Budget |

Mail digest runs too, without an address. The first logins of Actual, n8n and KitchenOwl
were claimed right after the start; their passwords are in `initial-logins.env` on the
server, next to the Gotify and Tiny Tiny RSS ones in their `services/*/.env`.

## Setup

1. Create DNS A records for the addresses above. Do not add AAAA records for the
   VPN-only ones unless the VPN also carries IPv6: phones would go around the VPN.
2. Check space first: `df -h`. Allow at least 20 GB free for the images.
3. Fill in the settings and create everything:

   ```bash
   cp .env.example .env
   nano .env
   ./setup.sh
   ```

   `ENABLED` lists the apps to set up. Only these get a Caddy site and a card on the
   front page, so Caddy does not ask for certificates of names without DNS.

4. Connect Caddy.
   - **Caddy of Nextcloud AIO** (`CADDY_MODE=aio`): enable the "caddy" community
     container in the AIO interface first. `./setup.sh` then copies the sites into
     `/data/caddy-imports/` of `nextcloud-aio-caddy`, checks them and reloads Caddy.
     The apps join the `nextcloud-aio` network, so Caddy reaches them by name. AIO
     updates keep both. Nothing else to do.
   - **Caddy in Docker:** connect it to the shared network with
     `docker network connect proxy CADDY_CONTAINER`, and add the `proxy` network to its
     compose file so it stays. Mount `caddy/new-services.caddy` into the container.
     Then add `import /path/to/new-services.caddy` to the Caddyfile and reload Caddy.
   - **Caddy on the host:** add `import /path/to/new-services.caddy` to the Caddyfile and
     reload Caddy.

   The network Caddy is on is written into every app's `.env` as `PROXY_NETWORK`
   (`proxy`, or `nextcloud-aio` in aio mode).
5. Start Gotify, log in as `admin` (password in `services/gotify/.env`), create an
   application and put its token into `services/diun/.env`.
6. Start the rest, a few at a time:

   ```bash
   ./setup.sh up gotify diun homer
   ./setup.sh up actual spliit tt-rss navidrome
   ./setup.sh up n8n photoprism home-assistant kitchenowl
   ```

7. Open Actual, n8n, Home Assistant and KitchenOwl right away: the first visitor sets the password.
8. Kanban board and calendar: in Nextcloud, install the apps Deck, Notes and Calendar.

## VPN only

`VPN_ONLY` in `.env` lists the apps that answer only to `VPN_IPS`. Everyone else gets a
403. Run `./setup.sh` after a change (in aio mode it reloads Caddy, otherwise reload it
yourself). With `VPN_ONLY` empty every app is public and `VPN_IPS` may stay empty: then
only the app's own login protects it. Homer and Spliit have none.

- The phone or laptop must send traffic for this server through the tunnel: its
  WireGuard `AllowedIPs` needs `0.0.0.0/0` or this server's public IP as `/32`.
- To protect an existing site (Paperless, Duplicati), add `import vpn_only` to its block.
- Getting a 403 inside the VPN? Look up the address Caddy sees in its access log and
  add that to `VPN_IPS`. Never add a whole Docker range without checking that outside
  visitors do not appear with a Docker address too.

These have to stay public: mail, Matrix (other servers connect to it), Jitsi for guests,
and Nextcloud if you share links.

## Notes and the Kanban board

Write notes in the Nextcloud Notes app, in the browser or with "Nextcloud Notes" on the
phone. Put `#todo` anywhere in a note and a card with the text and a link to the note
appears on your Deck board a few minutes later. The note's first line becomes the title.

1. In Deck, create a board called `Personal` with at least one list.
2. In Nextcloud > personal settings > Security, create an app password.
3. Fill in `services/notes-to-deck/.env`. `TAGS` decides which tag goes to which board.
4. `./setup.sh up notes-to-deck`

Each note gives one card per tag. Editing the note later does not change the card, and
moving or deleting the card does not change the note.

## Calendar on the iPhone

Nextcloud is already a calendar server, so there is no extra container.

1. Nextcloud > personal settings > Security: create an app password for the phone.
2. iPhone settings > Apps > Calendar > Calendar Accounts > Add Account > Other >
   Add CalDAV Account. Enter the server, your Nextcloud user name and the app password.
3. If it does not find the account, use the full address as server:
   `https://YOUR-NEXTCLOUD/remote.php/dav/principals/users/USERNAME/`

Changes sync both ways. Calendars are shared with other people in the Nextcloud calendar.
Leave Nextcloud public for this, or the calendar syncs only while the VPN is on.

## Notes per app

- **Homer** asks for a login if `HOME_PASSWORD` is set in `.env` (user `HOME_USER`, default
  `home`). Caddy stores only a bcrypt hash of it. Run `./setup.sh` again after changing it.
- **Homer** shows a green or red dot on each card: whether the app answers, checked by the
  browser every minute. It asks `https://home.DOMAIN/status/NAME`, which Caddy passes to one
  fixed health address of that app (GET and HEAD only), so the browser stays on one site.
  Nextcloud, Paperless, Vaultwarden, Element, Jitsi and an external PhotoPrism (`URL_PHOTOS`)
  are checked through their public addresses.
- **Actual Budget** gets transactions from European banks through Enable Banking, which
  is free for your own accounts. Redirect address:
  `https://budget.DOMAIN/enablebanking/auth_callback`. You start a sync with a click, and
  the bank asks for new approval at least every 90 days.
- **Tiny Tiny RSS** deletes articles, read or unread, 14 days after they were last seen in
  their feed (`KEEP_DAYS` in its `.env`). Star an article to keep it. The mail digests
  under "Published articles" are not deleted.
- **PhotoPrism** reads `PHOTOS_PATH` without changing it. Upload through Nextcloud.
- **Navidrome** plays the files in `MUSIC_PATH`. It has no catalogue of its own. Use any
  Subsonic app on the phone.
- **Home Assistant** runs on the server, so it cannot find devices at home by itself. Devices
  at home send to it instead, e.g. a Meshtastic node over MQTT. Extra parts go into
  `config/packages/` (examples in `services/home-assistant/examples/`, e.g. air quality from
  Open-Meteo without a key).
  The front page can show a weather and air-quality line from it: set up
  `examples/homer-weather.yaml` and put the token of a read-only Home Assistant user into
  `HOME_ASSISTANT_TOKEN`. Caddy adds the token and reads only that one entity.
- **Spliit** has no login: whoever has a group's link can see and edit it. Pictures of
  receipts are stored in its own small S3 storage (`spliit-s3`), which Caddy serves at
  `https://spliit.DOMAIN/spliit-uploads/`: anyone with a picture's address can open it,
  nobody can list them. For receipt scanning, put an OpenAI-compatible key and models into
  `services/spliit/.env` and set `ENABLE_RECEIPT_EXTRACT=true` (see the comments there).
- **KitchenOwl:** open it right after the start, since the first visitor creates the admin
  account. Then add accounts for the others there. In the phone app, choose your own server
  and enter `https://kitchenowl.DOMAIN`.
- **Mail digest** starts a local model at 05:00 and mails you the result. It needs about 8 GB
  of free memory while it runs and 7 GB of disk. Put the mailbox password into
  `services/mail-digest/.env`, start it with `./setup.sh up mail-digest`, wait for
  "download finished" in `docker compose logs -f digest`, then try it without sending:
  `docker compose exec digest python /app/digest.py --preview`
  It can read several mailboxes (`IMAP_USER_2`, `IMAP_PASSWORD_2`, ... in its `.env`) and
  send to several addresses (`MAIL_TO=a@example.com,b@example.com`). With `POST_TO_RSS=true`
  it also (or only) appears as an article in Tiny Tiny RSS, under "Published articles".
  With `MOVE_TO=Cleaned` the mails it summarised are moved to that folder once the digest
  is delivered; other mails stay where they are.
  Unread mails that need you (someone waiting for an answer, deadlines, payments, security
  warnings, review requests) are listed first under "Handle first" and never moved. Senders
  in `PRIORITY_FROM` always count.
  With `FEED_FOLDER=Feed` and `PAPER_TRAIL_FOLDER="Paper Trail"` it sorts like HEY, by
  sender: `senders.txt` says per address or domain `imbox`, `feed` or `paper` (copy
  `senders.example.txt`). Unknown senders stay in INBOX and appear under "New senders" with
  a suggestion; subjects about security, deadlines or data protection always stay. The model
  only suggests, it never moves mails. The digest starts with a to-do checklist (with due
  dates where the mail names one) and lists what was filed where.
  To catch up once on all unread mails of any age (no news):
  `docker compose exec digest python /app/digest.py --unread`
  For the news part, turn on Preferences > Enable API in Tiny Tiny RSS. The summary has one
  overview per feed category, so sort your feeds into categories there. Articles stay unread.
- **n8n** is pinned to one version. Change `N8N_VERSION` in its `.env` to update.
- **n8n and the local model:** in n8n, add an Ollama credential with the base URL
  `http://digest-model:11434` and no API key, then pick the model `gemma4:e4b-it-qat`. This
  needs `mail-digest` running. The model answers one request at a time, so do not schedule
  workflows between 05:00 and about 06:30. More models:
  `docker compose exec digest-model ollama pull NAME` in `services/mail-digest`.

## Server reports

Each server sends its state to Gotify, one Gotify application per server with
"server" in its description:

- `scripts/server-check.sh`, daily at 04:15: pending Ubuntu updates (and how many are
  security updates), a needed reboot, disks at 90 % or more, unhealthy containers.
  Install it on a server with
  `scripts/install-server-check.sh NAME https://gotify.DOMAIN APP_TOKEN` (as root).
- diun (`services/diun`), daily at 04:00: new images of the running containers. For another
  server, copy the folder there with a `.env` (its own `SERVER_NAME` and app token) and run
  `docker compose up -d`. It reports images that change from then on, not the ones that
  were already outdated when it started.

You see the messages in the Gotify app, as the feed `https://gotify.DOMAIN/rss/FEED_TOKEN`
(`services/gotify/.env`, subscribed in Tiny Tiny RSS) and in the "Servers" part of the
morning digest, which marks a server with ⚠ if it has updates, needs a reboot or did not
report for 26 hours. Servers without reports can be listed there with `SERVERS_UNMONITORED`.
Nothing is updated automatically.

## Updating an app

```bash
cd services/NAME && docker compose pull && docker compose up -d
```

## Backup

On each server, as root: `backup/install.sh`, then follow what it prints.
It saves all volumes, mounted folders and compose folders, plus a dump of every Postgres
and MariaDB database. Kept: 7 daily, 4 weekly, 6 monthly.

Read the output of the first run. `SKIPPED` marks folders it did not save, such as
data that lies on a network drive.

```bash
server-backup                             # run now
server-restore list SERVER                # what is in there
server-restore project SERVER PROJECT     # bring one back
server-restore dumps SERVER /tmp/dumps    # only the database dumps
```

A nightly copy of a running database's files may be inconsistent. After a crash, restore
the project and, if its database does not start, load the dump into an empty one.

Not included: virtual machines such as Android. Shut the VM down and add its disk image
to `EXTRA_PATHS`, or export it now and then.
