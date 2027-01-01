# Troubleshooting

Start with:

```bash
docker compose ps
docker compose logs migrate bootstrap cadence
```

Configuration lives in [`.env.example`](.env.example); the daemon reference is
[`.env.daemon.example`](.env.daemon.example).

## Nodes are blocked with `secret detected` after sync

The public-content scanner quarantines snapshots that look like they contain
credentials and opens a critical incident per node; this is intentionally
strict, but historical test fixtures or `secrets.ex` source files can trip it.
After upgrading to an image with narrower scanner rules, re-check open
push-scan incidents (source the generated runtime env in the release shell):

```bash
docker compose exec cadence /bin/sh -c \
  'set -a; . /secrets/app.env; set +a; exec /app/bin/cadence eval "Cadence.Server.Release.recheck_incidents()"'
```

Incidents whose snapshot now scans clean resolve automatically; still-risky
snapshots stay open. The release shell runs in a separate VM, so open browser
pages refresh on reload. Add local env files (`*.env`, `.env`) to `CAD_IGNORE`
in the daemon config so future snapshots exclude them, and rotate any
credential that was actually committed.

## `docker compose up -d` fails with `unauthorized`

The image is in a private GHCR package and this machine has no registry
credentials. `docker compose ps` is empty because nothing was created.

Log in with a token that has `read:packages`, or make the package public
(GitHub → Packages → `cadence` → Package settings):

```bash
echo "$GHCR_PAT" | docker login ghcr.io -u <github-user> --password-stdin
```

With no registry access, build from a checkout:

```bash
docker build -f docker/Dockerfile -t ghcr.io/vyynl/cadence:latest .
docker compose up -d
```

## `/health` returns `502`

The proxy cannot reach the app. The app publishes on `CAD_HTTP_BIND`
(`127.0.0.1` by default); only the bundled Caddy shares the stack network.

Attach the proxy to the `cadence-prod` network, or set
`CAD_HTTP_BIND=0.0.0.0` and firewall the port. Check the app first:

```bash
curl -fsS http://127.0.0.1:4000/health   # {"status":"ok"}
```

If that fails, read the app logs before blaming the proxy.

## Passkeys fail on TrueNAS

The browser reports an origin or RP ID mismatch. The relying-party settings
must match the address bar: reaching the stack at `https://nas.local` while the
public origin says `https://cadence.example.com`, or using an untrusted
`internal` TLS certificate, fails every ceremony.

Set the public origin, WebAuthn RP ID (hostname only, no scheme or port), and
WebAuthn origin to the same address. The RP ID is permanent: changing it
invalidates every credential. A mismatch fails boot, so read `logs cadence`
before the browser console.

## Daemon cannot reach the server

If the server is on another machine, verify the server URL, token, and
certificate. No Docker `--network` flag is involved for a remote origin, LAN, or
Tailscale address.

For a server in a container on the same machine: the daemon container cannot
reach `http://localhost:4000` (that is itself), and `host.docker.internal` does
not help because the app publishes on loopback by default. Put the daemon on
the stack network and dial the service name:

```bash
docker run … --network cadence-prod_default \
  -e CAD_SERVER_URL=http://cadence:4000 …
```

`cadence-prod_default` is for `docker-compose.yml`; the minimal stack uses
`cadence_default`. Prove reachability from inside the network:

```bash
docker run --rm --network cadence-prod_default curlimages/curl \
  -fsS http://cadence:4000/health
```

Also mount the state directory and project directories at the **same absolute
paths** inside and outside the container. SQLite stores absolute `git_dir` and
`work_dir` paths; a different mount target yields `eacces` on boot or
`project not found` on sync.

## Daemon logs `413 Content Too Large` or `422 invalid git objects`

`413` means a sync request body exceeded the server's `CAD_SYNC_MAX_BODY_BYTES`
or a reverse-proxy cap (Cloudflare also caps request bodies). The daemon
shrinks push/upload batches and chunks oversized nodes automatically; if a
request still fails, check the server build/env and proxy cap, and set
`CAD_SYNC_PUSH_MAX_BYTES` below the smallest one. `422 invalid git objects` on
an imported repository usually means an unsupported tree entry; update both
server and daemon. After fixing either side, clear the isolated nodes' backoff:

```bash
curl --unix-socket ~/.local/state/cadence/daemon.sock \
  -H 'content-type: application/json' -d '{}' http://localhost/sync/retry
```

Pass `{"project_id":"<uuid>"}` to reset only one project.

## Daemon logs `Unknown CA` or gets a `403`

The sync channel logs `TLS :client: ... Unknown CA` every few seconds while the
site opens in a browser, or the request returns an appliance block page (for
example `403 Web Filter Block Override`).

Check `curl -v https://cadence.example.com/health` from the host. If the issuer
is an inspecting firewall/proxy, point `CAD_SYNC_CA_FILE` at that CA, or (only
if you trust the path) disable verification with `CAD_SYNC_VERIFY_TLS=false`.
A block page is an HTTP response; no TLS setting bypasses it.

## A page loads, but every panel says `Loading…`

That is LiveView’s static render: the HTTP request succeeded, but the WebSocket
never connected.

1. In DevTools → Network → WS, reload and look for a `websocket?vsn=2.0.0`
   request. A pending/red entry confirms a proxy or network issue; `101` means
   the socket is healthy, so check the browser console instead.
2. Probe it directly (force HTTP/1.1; HTTP/2 cannot carry an upgrade):

   ```bash
   curl --http1.1 -sS -i -N -H 'Connection: Upgrade' -H 'Upgrade: websocket' \
     -H 'Sec-WebSocket-Version: 13' -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' \
     'https://cadence.example.com/live/websocket?vsn=2.0.0' | head -5
   ```

   `101` is healthy; `400` means the upgrade was stripped; a timeout means the
   origin leg never completed.
3. Forward the upgrade in your proxy (nginx: `proxy_http_version 1.1` plus the
   `Upgrade` and `Connection` headers). Caddy, Cloudflare Tunnel, and
   `tailscale serve` do it by default.
4. If you sign in over a private IP or Tailscale address, the default public
   cookie policy already allows a non-`Secure` cookie there; see
   [DEPLOY.md](DEPLOY.md#public-domain-with-private-access) if sign-in bounces
   back to `/sign-in`.

## Migrations pending, app never starts

The app waits for `migrate` and `bootstrap` to exit 0. A database failure or an
admin email with a password shorter than 12 characters stops it on purpose.

```bash
docker compose logs migrate bootstrap
docker compose run --rm migrate
docker compose run --rm bootstrap
```

Both are idempotent. If the database password changed after first boot, the
Postgres data directory still has the old role password; restore the original
volume rather than resetting it.

## See also

- [DEPLOY.md](DEPLOY.md) — layouts, private access, backups, upgrades.
- [README.md](README.md) — project overview and quick start.
