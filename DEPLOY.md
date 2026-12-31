# Deploying Cadence

One Compose file runs the published image: no local build, no host scripting,
and secrets are generated into a volume on first start. Every setting is
documented in [`.env.example`](.env.example).

## Quick start

```bash
cp .env.example .env        # edit the two required values
docker compose up -d
docker compose logs secrets # first-admin password, printed once
```

Open <http://localhost:4000>, sign in as the admin account, enroll TOTP, and
remove any `CAD_ADMIN_PASSWORD` you put in `.env`. The first account (or
earliest existing account on upgrade) is the site admin for **Dashboard
Config** (`/account/portfolio`); `mix cadence.user --email … --site-admin`
grants that to another account. `GET /health` returns `{"status":"ok"}` once
the stack is ready.

The `migrate` and `bootstrap` services run on every `up` and are idempotent, so
the app never starts against an unmigrated database.

## Layouts

| Situation | Use |
|---|---|
| Production stack (Docker actions, socket proxy, optional Caddy TLS) | [`docker-compose.yml`](docker-compose.yml) |
| One host over HTTP loopback, no actions | [`examples/localhost.yaml`](examples/localhost.yaml) |
| Paste-a-stack minimal (Portainer / TrueNAS stack editor) | [`examples/minimal.yaml`](examples/minimal.yaml) |
| Paste-a-stack with Caddy and actions (TrueNAS SCALE) | [`examples/truenas.yaml`](examples/truenas.yaml) |
| Existing reverse proxy (Traefik, nginx, ingress) | [`examples/behind-existing-proxy.yaml`](examples/behind-existing-proxy.yaml) |
| Bundled TLS | `docker compose --profile tls up -d` (see the TLS settings in `.env.example`) |

`docker-compose.yml`, `examples/truenas.yaml`, and
`examples/behind-existing-proxy.yaml` include the allowlisted Docker API proxy;
never mount the raw Docker socket into the app container. `examples/minimal.yaml`
and `examples/localhost.yaml` disable actions. To disable actions in the full
stack, set `CAD_ACTIONS_ENABLED=false` in `.env`.

## Images and tags

GHCR is canonical: `ghcr.io/vyynl/cadence` (server) and
`ghcr.io/vyynl/cadence-daemon`. The same tags are mirrored to Docker Hub
(`vyynl/cadence`, `vyynl/cadence-daemon`) when the repository secrets are set.

Tags: `latest` and `edge` on `master`, `v*` and `latest` on a release tag, and
`sha-<12>` on every build. Keep the `v` in release tags (`:v1.1.0`). Pin a tag
or digest for reproducible upgrades; `latest` moves.

## Public domain with private access

The public origin used for links, passkeys, and metadata can differ from the
address you sign in at and the address the daemon syncs to. The three settings
involved are documented in [`.env.example`](.env.example) (server) and
[`.env.daemon.example`](.env.daemon.example) (daemon).

### Tailscale (recommended)

```bash
tailscale serve --bg --https=443 http://127.0.0.1:4000
# browse https://<node>.<tailnet>.ts.net
```

`tailscale serve` is tailnet-only and provides a trusted certificate (HTTPS
certificates must be enabled in the tailnet admin console). Use
`tailscale funnel` only if you intend to publish it.

### LAN over HTTP

Set `CAD_HTTP_BIND=0.0.0.0` in `.env` and firewall the port, then browse
`http://<lan-ip>:4000`. The default session-cookie policy allows a non-`Secure`
cookie from a private host; that is required for sign-in over plain HTTP. If
you see the app load but panels stay on “Loading…”, see
[TROUBLESHOOTING.md](TROUBLESHOOTING.md).

### Daemon

Point the daemon at a reachable private address; a Tailscale or LAN URL works
over plain HTTP inside a trusted network, and the server still builds public
links from its own public origin.

```bash
# in .env.daemon
CAD_SERVER_URL=http://100.107.198.51:4000
CAD_AUTH_TOKEN=cad_...
```

## Backup and restore

Back up the database and Git/artifact volumes together; metadata without its
objects is unusable.

```bash
docker compose exec postgres pg_dump -U cadence cadence > cadence.sql
docker run --rm -v cadence-prod_cadence_data:/data -v "$PWD":/backup alpine \
  tar czf /backup/cadence-data.tgz -C /data .
```

Restore into an empty stack: start Postgres, load the SQL dump, extract the
data archive into `/data`, then `docker compose up -d`.

## Upgrades

```bash
CAD_SERVER_IMAGE=ghcr.io/vyynl/cadence:v1.1.0 docker compose pull
CAD_SERVER_IMAGE=ghcr.io/vyynl/cadence:v1.1.0 docker compose up -d
```

`migrate` and `bootstrap` run again on `up` and are idempotent. Rollback is not
automated: restore a backup, and never point two running stacks at one
database.

## See also

- [TROUBLESHOOTING.md](TROUBLESHOOTING.md) — `/health` 502, passkeys, WebSocket,
  daemon networking, TLS interception.
- [DAEMON.md](DAEMON.md) — run and configure the daemon.
- [README.md](README.md) — project overview and local quick start.
