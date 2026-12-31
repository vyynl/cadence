# Cadence

Local-first, self-hosted source control. History is a DAG of immutable
snapshots (one node per commit, no branches); each user moves their own session
pointer through it.

[![CI](https://github.com/vyynl/cadence/actions/workflows/ci.yml/badge.svg)](https://github.com/vyynl/cadence/actions/workflows/ci.yml)
[![Demo smoke](https://github.com/vyynl/cadence/actions/workflows/demo-smoke.yml/badge.svg)](https://github.com/vyynl/cadence/actions/workflows/demo-smoke.yml)
[![Image: ghcr.io/vyynl/cadence](https://img.shields.io/badge/image-ghcr.io%2Fvyynl%2Fcadence-blue)](https://github.com/vyynl/cadence/pkgs/container/cadence)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

## Quick start

### 1. Run the server

Save this stack as `compose.yaml` and edit the two `# EDIT` values. It pulls
the published `ghcr.io/vyynl/cadence:latest` and PostgreSQL images, generates
secrets into a volume, migrates the database, and creates the first admin
account with a generated password.

```yaml
name: cadence

x-cadence-env: &cadence-env
  CAD_PUBLIC_URL: "http://localhost:4000" # EDIT: your public origin (scheme included)
  CAD_ADMIN_EMAIL: "admin@example.com" # EDIT: first admin account
  CAD_ACTIONS_ENABLED: "false"
  CAD_LLM_PROVIDER: "deepseek"
  CAD_LLM_API_KEY: ""
  CAD_LLM_MODEL: "deepseek-chat"
  CAD_LLM_BASE_URL: "https://api.deepseek.com"

services:
  secrets:
    image: alpine:3
    restart: "no"
    volumes:
      - cadence-secrets:/secrets
    command:
      - /bin/sh
      - -c
      - |
        set -eu
        d=/secrets
        gen() { head -c "$$1" /dev/urandom | od -An -tx1 | tr -d ' \n'; }
        [ -s "$$d/skb" ] || gen 64 > "$$d/skb"
        [ -s "$$d/dbp" ] || gen 24 > "$$d/dbp"
        [ -s "$$d/adm" ] || { gen 16 > "$$d/adm"; echo "First-admin password: $$(cat $$d/adm)"; }
        printf 'CAD_SECRET_KEY_BASE=%s\nCAD_DATABASE_URL=ecto://cadence:%s@postgres:5432/cadence\nCAD_ADMIN_PASSWORD=%s\n' \
          "$$(cat "$$d/skb")" "$$(cat "$$d/dbp")" "$$(cat "$$d/adm")" > "$$d/app.env"
        chmod 644 "$$d"/*

  postgres:
    image: postgres:16-alpine
    restart: unless-stopped
    environment:
      POSTGRES_USER: cadence
      POSTGRES_DB: cadence
      POSTGRES_PASSWORD_FILE: /secrets/dbp
    volumes:
      - cadence-pg:/var/lib/postgresql/data
      - cadence-secrets:/secrets:ro
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U cadence -d cadence"]
      interval: 5s
      retries: 12
    depends_on:
      secrets:
        condition: service_completed_successfully

  migrate:
    image: ghcr.io/vyynl/cadence:latest
    restart: "no"
    environment: *cadence-env
    volumes:
      - cadence-secrets:/secrets:ro
    command:
      - /bin/sh
      - -c
      - >-
        set -a; . /secrets/app.env; set +a;
        exec /app/bin/cadence eval 'Cadence.Server.Release.migrate()'
    depends_on:
      postgres:
        condition: service_healthy

  bootstrap:
    image: ghcr.io/vyynl/cadence:latest
    restart: "no"
    environment: *cadence-env
    volumes:
      - cadence-secrets:/secrets:ro
    command:
      - /bin/sh
      - -c
      - >-
        set -a; . /secrets/app.env; set +a;
        exec /app/bin/cadence eval 'Cadence.Server.Release.bootstrap_admin()'
    depends_on:
      migrate:
        condition: service_completed_successfully

  cadence:
    image: ghcr.io/vyynl/cadence:latest
    restart: unless-stopped
    environment: *cadence-env
    command:
      - /bin/sh
      - -c
      - >-
        set -a; . /secrets/app.env; set +a;
        exec /app/bin/cadence start
    ports:
      - "127.0.0.1:4000:4000"
    volumes:
      - cadence-secrets:/secrets:ro
      - cadence-data:/data
    depends_on:
      migrate:
        condition: service_completed_successfully
      bootstrap:
        condition: service_completed_successfully

volumes:
  cadence-secrets:
  cadence-pg:
  cadence-data:
```

Then pull and start the stack:

```bash
docker compose pull
docker compose up -d
docker compose logs secrets # first-admin password, printed once
```

Open <http://localhost:4000>, sign in, and enroll TOTP. For Docker actions,
bundled TLS, Portainer/TrueNAS stacks, or an existing reverse proxy, see
[DEPLOY.md](DEPLOY.md), [`docker-compose.yml`](docker-compose.yml), and
[`examples/`](examples/). Every optional setting is documented in
[`.env.example`](.env.example).

### 2. Run the daemon

The daemon watches your code, commits snapshots locally, and syncs to the
server. No Elixir toolchain is needed for the published image. Mint a token at
`/auth/tokens/new`, then run from the directory you want to serve as your
project **hub**:

```bash
STATE="$HOME/.local/state/cadence"
mkdir -p "$STATE"
docker run --rm -it --user "$(id -u):$(id -g)" \
  -v "$STATE:$STATE" -e CAD_STATE_DIR="$STATE" \
  -v "$PWD:$PWD" -e "CAD_PROJECTS_ROOT=$PWD" \
  ghcr.io/vyynl/cadence-daemon:latest setup

docker run -d --name cadence-daemon --restart unless-stopped \
  --user "$(id -u):$(id -g)" \
  -v "$STATE:$STATE" -e CAD_STATE_DIR="$STATE" \
  -v "$PWD:$PWD" \
  ghcr.io/vyynl/cadence-daemon:latest
```

Every direct child of the hub is registered automatically. Git repositories
import their history (`imported` flag); plain directories get one snapshot of
the current tree, then normal watching. From a checkout, `scripts/cadence-up.sh`
does setup, start, and registration in one command. See [DAEMON.md](DAEMON.md)
for compose/release installs, the project hub, and manual registration.

## What’s in the box

- **Portfolio dashboard** — a Spotlight for site-admin-starred projects with
  short project primers and real recent-node charts, plus activity-ordered
  cards for every public project and a dark-default persisted light/dark theme.
- **Dashboard Config** — admin-only Portfolio Studio (`/account/portfolio`):
  curated and custom RGB palettes, logo/favicon colors, site/banner branding,
  profile picture upload/link/crop, and a draggable block layout with Bio,
  automated stats/activity, Markdown Note, and project blocks, hover variation
  previews, and a live preview. Defaults preserve the original dashboard.
  Site admins star/unstar projects for the Spotlight from the project header;
  owners/trusted members can set a short project primer there too.
- **Global search** — header finder (`/` or ⌘K/Ctrl-K) with fuzzy autocomplete
  across projects, session nodes, preview-snapshot file paths/contents, and
  languages (`lang:elixir`), with keyboard navigation and redacted, quarantine-
  safe snippets.
- **Project workspace** — read-only horizontal session strip above a full-width
  preview, repository browser, rendered README and Markdown files
  (syntax-highlighted code), and paged history.
- **Local daemon** — project hub, debounced watcher, local Git store, offline
  commits, Git history import, and a Unix-socket API.
- **Review and automation** — meld/union proposals, optional AI commit
  messages and docs updates, quarantine/redaction scanning, and Docker actions
  through an allowlisted socket proxy.
- **Accounts** — operator-created users, Argon2id passwords, mandatory TOTP,
  recovery codes, optional passkeys/OAuth, DB-backed sessions, and hashed
  daemon tokens.

## AI features (optional)

Commit messages, doc automation, and meld conflict resolution use an
OpenAI-compatible model. Configure the `CAD_LLM_*` settings in
[`.env.example`](.env.example) and [`.env.daemon.example`](.env.daemon.example).
Without a key, commits still land, doc jobs are skipped, and a conflicting
union fails with an incident; conflict-free unions still resolve.

## Demo

```bash
docker compose -f docker-compose.demo.yml up -d --build
```

Seeded server at <http://localhost:4000>; credentials and tour are in
[DEMO.md](DEMO.md).

## Docs

| Document | Contents |
|---|---|
| [DEPLOY.md](DEPLOY.md) | Production stack, layouts, TLS, private access, backups, upgrades |
| [DAEMON.md](DAEMON.md) | Container, compose, and release installs; project hub; registration |
| [ARCHITECTURE.md](ARCHITECTURE.md) | Components, DAG, sync/proposals, auth, storage |
| [DEMO.md](DEMO.md) | Seeded demo stack and walkthrough |
| [DEVELOPMENT.md](DEVELOPMENT.md) | Toolchain, assets, tests, merge gate |
| [TROUBLESHOOTING.md](TROUBLESHOOTING.md) | Common deployment, WebSocket, daemon, and TLS fixes |
| [SECURITY.md](SECURITY.md) | Reporting, scope, supported versions |
| [CHANGELOG.md](CHANGELOG.md) | Releases and notable changes |

## Screenshots

![Portfolio dashboard: project spotlight, recent-node chart, header finder, project cards, and Powered by Cadence footer](.github/assets/portfolio-ui.png)

![Dashboard Config: profile picture panel, branding controls, live portfolio preview, and account tabs](.github/assets/studio-ui.png)

![Dashboard Config walkthrough: crop a profile picture, switch palette, hover a block variation preview, add a Bio block, drag it to the top, save, and see it on the public portfolio](.github/assets/studio-ux.webp)

![Cadence project overview: horizontal session strip above the rendered repository snapshot and README](.github/assets/dag-ui.png)

## License

MIT — see [LICENSE](LICENSE).
