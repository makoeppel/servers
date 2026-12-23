# Moving everything onto one server

The backup is also the moving van: save on the old server, restore on the new one. Old
servers stay untouched, only stopped, so going back means starting them and switching DNS.

## Before you start

**Is the server big enough?** mailcow alone needs 6 GB of memory, PhotoPrism wants 4 GB of
swap. With Nextcloud, Matrix, Jitsi and the Android VM, plan 32 GB of memory. Check on every
server with `free -h`, `df -h` and `docker stats --no-stream`.

**What gets worse:** if this one server is down, mail, passwords, chat and VPN are all down
together. So keep the backup password on paper, export Vaultwarden now and then, and keep the
provider's console login somewhere else than in Vaultwarden.

**Two servers are special:**

- **TeddyCloud:** Tonieboxes connect to port 443 and TeddyCloud handles that connection
  itself, so it cannot share the port with Caddy on one IP address. Its makers also advise
  against public hosting. Best place: a small device at home. Otherwise: a second IP address,
  with a firewall that lets in only your home.
- **mailcow:** a new IP address has no reputation with other mail providers. Move it last, or
  leave it where it is.

**Ports that must be free on the target**

| Service | Ports |
|---|---|
| Caddy | 80, 443 |
| Matrix | 8448 tcp and udp, plus the calling ports in your `vars.yml` |
| Jitsi | 10000 udp, 4443 tcp |
| mailcow | 25, 465, 587, 143, 993, 110, 995, 4190 |
| WireGuard | usually 51820 udp |

Check with `ss -tulpn`. Matrix calls (coturn) and Nextcloud Talk both like port 3478.

## Order

### 1. Save all servers

Install the backup on every server and run it once. Restore one small project as a test. Run
`scripts/import_config.sh NAME` on each and commit the result after reading it. For Matrix,
commit `inventory/` only after encrypting `vars.yml` with `ansible-vault`.

Lower the DNS TTL of all names to 300 seconds a day ahead.

### 2. New apps

See the README. They do not touch anything existing.

### 3. Vaultwarden

The pattern for every ordinary compose project:

```bash
# old server: stops everything there and saves a clean copy
server-backup --final

# new server
server-restore list vaultwarden
server-restore project vaultwarden PROJECT
```

Then change the ports in its compose file to `127.0.0.1:FREE_PORT:80`, or connect it to the
`proxy` network. Remove a Caddy or nginx that came along in the project. Add its site to the
Caddyfile, start it, check it, and switch DNS. An existing PhotoPrism moves the same way.

### 4. Matrix and Jitsi

The playbook has its own way, and it expects the same processor type on both servers:

1. Old server: `cd /etc/systemd/system/ && systemctl disable --now matrix*`
2. Copy the data: `rsync -aHAX --numeric-ids /matrix/ root@NEW:/matrix/`
3. In `vars.yml`, put the playbook's Traefik behind Caddy. The full block is in the playbook's
   `docs/configuring-playbook-own-webserver.md`, "Fronting the integrated reverse-proxy
   webserver". Caddy examples are in `examples/reverse-proxies/`.
4. Switch DNS and put the new IP into `inventory/hosts`
5. `just run-tags setup-system-user`, on the new server `chown -R matrix:matrix /matrix`, then
   `just run-tags install-all,start`

### 5. WireGuard

Restore it like Vaultwarden, or copy `/etc/wireguard` if it runs without Docker. Keep the keys.
If clients use a DNS name as endpoint, switching DNS is enough, otherwise edit each client.
Then set `VPN_IPS` to the client range, run `./setup.sh` and reload Caddy.
Keep SSH reachable without the VPN until this has worked for a few days.

### 6. mailcow, last

1. Test outgoing mail from the new server first: `nc -vz gmail-smtp-in.l.google.com 25`. Many
   providers block port 25 until you ask.
2. Set the reverse DNS entry of the new IP to the mail host name.
3. Copy with mailcow's own `create_cold_standby.sh` (set host and key at the top). Run it once
   ahead of time. For the move, run it, stop the old mailcow, and start the new one at once.
4. In `mailcow.conf`: `HTTP_BIND=127.0.0.1`, `HTTP_PORT=8080`, `HTTPS_BIND=127.0.0.1`,
   `HTTPS_PORT=8443`, `SKIP_LETS_ENCRYPT=y`. Caddy then gets the certificate, and a small
   script copies it to mailcow: see "Caddy v2" under Reverse Proxy in the mailcow docs.
5. Switch DNS: A record, and the IP in the SPF record if it is written there.

### 7. Clean up

Leave the old servers stopped for two weeks. Then check that a fresh `server-backup` of the new
server exists on both Storage Boxes, and cancel them.
