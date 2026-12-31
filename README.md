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

The production stack is one Compose file; secrets are generated in a volume on
first start and the full setting reference is [`.env.example`](.env.example).

```bash
cp .env.example .env        # edit the two required values
docker compose up -d
docker compose logs secrets # first-admin password, printed once
```

Open <http://localhost:4000>, sign in, and enroll TOTP. For Portainer/TrueNAS
stacks, bundled TLS, or an existing reverse proxy, see
[DEPLOY.md](DEPLOY.md) and the stack files under `examples/`.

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
for compose/release installs, manual registration, Neovim, and `mix cad.tui`.

## What’s in the box

- **Portfolio dashboard** — project spotlight with real recent-node charts,
  activity-ordered cards, fuzzy search, and a persisted light/dark theme.
  Site admins customize palette, branding, favicon, profile picture, and a
  draggable block layout from **Dashboard Config** (`/account/portfolio`):
  Bio blocks (with profile photo, upload/link, and crop/zoom), automated
  stats/activity, Markdown notes, and project blocks, with hover previews for
  each block variation. Profile pictures are also managed from Account
  settings.
- **Project workspace** — read-only DAG rail, node pane, repository browser,
  rendered README and Markdown files (syntax-highlighted code), and paged
  history.
- **Local daemon** — project hub, debounced watcher, local Git store, offline
  commits, Git history import, and a Unix-socket API.
- **Review and automation** — meld/union proposals, optional AI commit
  messages and docs updates, quarantine/redaction scanning, and Docker actions
  through an allowlisted socket proxy.
- **Clients** — the Neovim plugin (`cadence.nvim`) and the SSH-friendly terminal
  UI (`mix cad.tui`).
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
| [DAEMON.md](DAEMON.md) | Container, compose, and release installs; projects; Neovim/TUI |
| [ARCHITECTURE.md](ARCHITECTURE.md) | Components, DAG, sync/proposals, auth, storage |
| [DEMO.md](DEMO.md) | Seeded demo stack and walkthrough |
| [DEVELOPMENT.md](DEVELOPMENT.md) | Toolchain, assets, tests, merge gate |
| [TROUBLESHOOTING.md](TROUBLESHOOTING.md) | Common deployment, WebSocket, daemon, and TLS fixes |
| [SECURITY.md](SECURITY.md) | Reporting, scope, supported versions |
| [CHANGELOG.md](CHANGELOG.md) | Releases and notable changes |

## Screenshots

![Portfolio dashboard: project spotlight, recent-node chart, search, project cards, and Powered by Cadence footer](.github/assets/portfolio-ui.png)

![Dashboard Config: profile picture panel, branding controls, live portfolio preview, and account tabs](.github/assets/studio-ui.png)

![Dashboard Config walkthrough: crop a profile picture, switch palette, hover a block variation preview, add a Bio block, drag it to the top, save, and see it on the public portfolio](.github/assets/studio-ux.gif)

![Cadence project overview: DAG rail beside a rendered repository snapshot with syntax-highlighted Markdown code](.github/assets/dag-ui.png)

![Editing in Neovim, moving the session pointer in the DAG picker, and syncing the new node](.github/assets/sync.gif)

## License

MIT — see [LICENSE](LICENSE).
