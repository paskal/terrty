[![Build Status](https://github.com/paskal/terrty/workflows/build/badge.svg)](https://github.com/paskal/terrty/actions/workflows/ci-build.yml) [![Pull Status](https://github.com/paskal/terrty/workflows/pull/badge.svg)](https://github.com/paskal/terrty/actions/workflows/ci-pull.yml)

Source code for different (mostly, monitoring) services running on <https://terrty.net> which is primarily my blog.

Contains Zabbix Server [![Image Size](https://img.shields.io/docker/image-size/paskal/zabbix-server-mysql)](https://hub.docker.com/r/paskal/zabbix-server-mysql), Plausible, Remark42, Adminer, Newscope, Lighthouse CI, a small answers store for private pages, and Nginx serving https://terrty.net and https://ksinia.net, together with their databases (MySQL, PostgreSQL, ClickHouse), and a PostgreSQL server for applications hosted elsewhere.

For IPv6 work on Oracle Linux inside Oracle Cloud run:

```shell
sudo firewall-cmd --zone=public --add-port=80/tcp --permanent
sudo firewall-cmd --zone=public --add-port=443/tcp --permanent
sudo firewall-cmd --zone=public --add-port=443/udp --permanent
sudo firewall-cmd --zone=public --add-port=25432/tcp --permanent
sudo firewall-cmd --reload
```

Over IPv4 Docker publishes these ports past firewalld by itself.

The Zabbix server port 10051 stays out of the public zone: Docker publishes it past firewalld, so agent addresses are allow-listed in the `DOCKER-USER` chain with firewalld direct rules (`sudo firewall-cmd --permanent --direct --get-all-rules`).

### Container Monitoring with Telegram Alerts

The `telegram-notifier` service monitors Docker containers and sends Telegram alerts when they stop, restart, or become unhealthy. Currently configured to monitor `zabbix-server`, `zabbix-web`, and `lhci` containers.

**Setup:**

1. Create a Telegram bot:
   - Message [@BotFather](https://t.me/BotFather) on Telegram
   - Send `/newbot` and follow the instructions
   - Copy the bot token

2. Get your chat ID:
   - Message [@userinfobot](https://t.me/userinfobot) on Telegram
   - Copy your chat ID

3. Update `private/environment/telegram-notifier.env`:
   - Set `TELEGRAM_NOTIFIER_BOT_TOKEN` to your bot token
   - Set `TELEGRAM_NOTIFIER_CHAT_ID` to your chat ID

4. Start the monitoring service:
   ```shell
   docker compose up -d telegram-notifier
   ```

**To monitor additional containers:** Add the label `telegram-notifier.monitor: true` to any service in `docker-compose.yml`.

### Docker disk cleanup

`config/cron/docker-prune.cron` removes dangling images and week-old build cache every night. Install it after cloning, and again after editing it:

```shell
sudo install -o root -g root -m 0644 config/cron/docker-prune.cron /etc/cron.d/docker-prune
```

### Answers on private pages

`rodnya-api` (`config/rodnya-api`) stores what visitors select and write on the private static pages under `/rodnya/<16 hex>/`; nginx sends `/rodnya/<page>/api/` to it. It accepts a page only if `private/rodnya/<page>/index.html` exists, keeps one append-only log per page in `private/rodnya-data/<page>.jsonl`, and shows all answers at `/rodnya/<page>/api/admin/<ADMIN_KEY>/` with `export.json` and `log.jsonl` downloads there. Setup after cloning:

```shell
openssl rand -hex 16 | sed 's/^/ADMIN_KEY=/' > private/environment/rodnya-api.env
mkdir -p private/rodnya-data
docker run --rm -v "$PWD/private/rodnya-data:/d" alpine chown 65534:65534 /d
docker compose up -d --build rodnya-api
```

The image is built on the server, so rerun the last command after changing its code.

### PostgreSQL for applications hosted elsewhere

`ksinia-pg` is a PostgreSQL 19 server for the ksinia.net applications, which run on other hosts and connect over the internet with a URL of the form

```
postgres://<name>:<password>@pg.ksinia.net:25432/<name>
```

It is the only database here with a published port, so `config/ksinia-pg/pg_hba.conf` keeps the rules short: TLS only, every role reaches just the database that carries its name, and the superuser has no network login at all. Administration goes through the container:

```shell
docker exec -it -u postgres ksinia-pg psql
```

The server presents the `*.ksinia.net` certificate that `le-dns-updater-ksinia` keeps renewing. `config/ksinia-pg/tls-entrypoint.sh` gives PostgreSQL its own copy and reloads it within ten minutes of a renewal, so clients can use `sslmode=verify-full`.

Setup after cloning, with one `APP_PASSWORD_<name>` line per database:

```shell
mkdir -p private/environment
(umask 077; { echo "POSTGRES_PASSWORD=$(openssl rand -hex 24)"; echo "APP_PASSWORD_myapp=$(openssl rand -hex 24)"; } > private/environment/ksinia-pg.env)
docker compose up -d ksinia-pg
```

The first start creates a role and a database for every such line. To add one later, or to change a password, edit the file and run:

```shell
docker compose up -d ksinia-pg
docker exec -u postgres ksinia-pg /docker-entrypoint-initdb.d/app-databases.sh
```

`scripts/pg-copy.sh` moves an existing database in: it copies the `public` schema from one connection URL to another and fails unless the source stayed unchanged during the run and both sides then hold the same rows, sequences and schema. It needs only Docker, on any machine that can reach both databases:

```shell
SRC_URL=postgres://... DST_URL=postgres://... scripts/pg-copy.sh
```

### APIs of the ksinia.net applications

`erudite-api` and `melodic-api` are Node.js backends built on the server from public repositories: `config/erudite-api/Dockerfile` and `config/melodic-api/Dockerfile` fetch the newest commit of the branch and record it in `/app/REVISION`. nginx serves them as `erudite-api.ksinia.net` and `melodic-api.ksinia.net` (`config/nginx/conf.d/ksinia-apis.conf`), with WebSocket upgrades on erudite's `/socket/`. Each reads its database URL and keys from `private/environment/<name>.env`. Both belong to the profile `ksinia-apis`, so a plain `docker compose up -d` leaves them alone; each is started by name. To build and start one, or to rebuild it from the newest commit:

```shell
docker compose build --pull erudite-api && docker compose up -d erudite-api
```

The `ksinia-hook` tasks `erudite-api` and `melodic-api` rebuild the image and restart the service only when it is already running. nginx picks up the two sites at its next reload, so after the site file first arrives run `docker exec nginx nginx -t && docker exec nginx nginx -s reload` once; rebuilds need no reload.

### ukeeper

`docker-compose-ukeeper.yml` runs [ukeeper-worker](https://github.com/ukeeper/ukeeper-worker) with [ukeeper-readability](https://github.com/ukeeper/ukeeper-readability) and its MongoDB: a link mailed to a Gmail label comes back as the article, and as an EPUB with its pictures when the sender is mapped to a Kindle address. Mail goes in and out through the Gmail account. The worker also serves a site at `ukeeper.terrty.net` through nginx (`config/nginx/conf.d/ukeeper.terrty.net.conf`): a setup page and a bookmarklet that sends the open page to the sender's Kindle. Images are built from the two repositories on an arm64 machine and loaded here, tagged `ukeeper-worker:terrty` and `ukeeper-readability:terrty`:

```shell
docker build --build-arg SKIP_TEST=true -t ukeeper-worker:terrty ~/code/ukeeper-worker
docker build --build-arg SKIP_TEST=true -t ukeeper-readability:terrty ~/code/ukeeper-readability
docker save ukeeper-worker:terrty ukeeper-readability:terrty | gzip -1 | ssh terrty 'gunzip | docker load'
```

Each service reads `private/environment/ukeeper-<service>.env`: the worker its `IMAP_*` (with `IMAP_MAILBOX`, the label) and `SMTP_*` settings with a Gmail app password, readability `MONGO_URI`, `CREDS` and `OPENAI_API_KEY`, MongoDB its root credentials. The worker keeps its state in `private/ukeeper/worker-var/confirm.json`; the `deliver_to` map there sends a sender's articles to a Kindle address. Edit it while the worker is stopped. The directory must belong to uid 1001, the image's app user, so create it before the first start:

```shell
mkdir -p private/ukeeper/worker-var private/ukeeper/mongo && sudo chown -R 1001:1001 private/ukeeper/worker-var
docker compose -f docker-compose-ukeeper.yml up -d
```

The profile `test` adds a mail server without a public port and a mail sink on `127.0.0.1:18025`, for end-to-end runs.

### Deploy hooks

`updater` runs the tasks in `config/updater.yaml` when CI calls its hook URL. `watchdog-hook` (`config/watchdog-hook.yaml`) and `ksinia-hook` (`config/ksinia-hook.yaml`, the deploys of the ksinia.net applications) do the same with keys of their own, and `config/nginx/conf.d/hooks.conf` sends each task name to its container. Each reads its file once, at start, through a single-file mount that keeps showing the old file after `git pull`. After changing one of them, restart its container on the server:

```shell
docker compose restart updater watchdog-hook ksinia-hook
```

Setup of `ksinia-hook` after cloning:

```shell
(umask 077; echo "KEY=$(openssl rand -hex 24)" > private/environment/ksinia-hook.env)
docker compose up -d ksinia-hook
docker exec nginx nginx -t && docker exec nginx nginx -s reload
```

A change to `config/nginx/conf.d/hooks.conf` takes effect at the next nginx reload, so reload it the same way after one. The repositories that call these tasks hold the key as their `UPDATER_KEY` secret.

A task that recreates a container nginx proxies to ends with `nginx -s reload`, because nginx resolves an upstream name only when it loads its configuration. The ksinia.net API sites resolve theirs per request, so their tasks skip the reload.

### Zabbix Agent

Zabbix Agent setup for monitored hosts is in the separate file, `docker-compose-zabbix-agent.yml`.

The server accepts only PSK-encrypted connections, from agents and from `zabbix_sender` alike, and each host has its own key. To add a host:

1. Allow-list its public address for port 10051 (see the firewall note above):
   ```shell
   for m in "" --permanent; do sudo firewall-cmd $m --direct --add-rule ipv4 filter DOCKER-USER 0 -i <public-interface> -p tcp --dport 10051 -s <host-ip> -j RETURN; done
   ```
2. On the monitored host, next to `docker-compose-zabbix-agent.yml`, create the key readable by root only:
   ```shell
   (umask 077; openssl rand -hex 32 > zabbix-agent.psk)
   ```
   An agent that runs as its own user (uid 1997) instead of root needs `chown 1997:1997 zabbix-agent.psk`.
3. In Zabbix, create the host with `ZBX_HOSTNAME` as its name. On its Encryption tab set "Connections to host" to PSK, tick only PSK under "Connections from host", and enter `ZBX_TLSPSKIDENTITY` and the key. An identity can carry only one key across the whole server, so give every host its own.
4. Start the agent: `docker compose -f docker-compose-zabbix-agent.yml up -d`. Within two minutes the host shows the agent as available, and the server log has no `connection of type "unencrypted" is not allowed` lines for it.

`zabbix_sender` on such a host runs inside the agent container with the same key, so its values land on that host:

```shell
docker exec zabbix-agent sh -c 'exec zabbix_sender -z "$ZBX_SERVER_HOST" -s "$ZBX_HOSTNAME" --tls-connect psk --tls-psk-identity "$ZBX_TLSPSKIDENTITY" --tls-psk-file "$ZBX_TLSPSKFILE" "$@"' zabbix_sender -k <key> -o <value>
```

The agent on this server itself (host "Zabbix server") reads its key from `private/environment/zabbix-agent.psk`, created the same way; compose refuses to start the agent without it.
