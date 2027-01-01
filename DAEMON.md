# Cadence daemon

The daemon is the local half of Cadence. It watches project directories,
commits debounced snapshots to a local Git store, serves the Neovim plugin and
terminal UI over a Unix socket, and syncs nodes to a Cadence server. It keeps
working offline.

Configuration reference: [`.env.daemon.example`](.env.daemon.example).

## Quick start (container)

Mint a token at `/auth/tokens/new` on your server, then run these commands from
the directory you want to serve as the **project hub**:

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

`setup` prompts for the server URL, token, and optional LLM settings, stores
them in `$STATE/daemon.env` (mode 0600), migrates the database, and verifies the
connection by printing `server authenticated` (or the failure reason). The
second command starts the daemon with the socket at `$STATE/daemon.sock`. Create
`$STATE` on the host and keep the same `--user` for both commands.

The hub registers every direct child directory automatically. A Git repository
imports its history (nodes carry the `imported` flag); a plain directory gets
one imported snapshot of its current tree, then normal watching. Hidden entries
and overlapping paths are skipped; deleting or renaming a child does not delete
its project. Mount the hub at the same absolute path inside and outside the
container.

From a checkout, `scripts/cadence-up.sh [DIR]` does setup, start, and
registration in one idempotent command; it accepts `--slug`, `--name`, `--host`
(release binary), and `--require-connection`. `CAD_NETWORK` is only for a
same-machine server container.

## Other installs

### Compose

Needs Docker Compose 2.24+.

```bash
docker compose -f docker-compose.daemon.yml run --rm daemon \
  bin/cadence_daemon eval "Cadence.Daemon.Release.migrate()"
docker compose -f docker-compose.daemon.yml up -d
```

Copy `.env.daemon.example` to `.env.daemon`, set the server URL and token, and
mount project or hub directories at the same absolute path; see the comments in
[`docker-compose.daemon.yml`](docker-compose.daemon.yml).

### Release

Build on the target OS/architecture; the release bundles ERTS.

```bash
MIX_ENV=prod mix release cadence_daemon
_build/prod/rel/cadence_daemon/bin/cadence_daemon eval "Cadence.Daemon.Release.migrate()"
_build/prod/rel/cadence_daemon/bin/cadence_daemon start
```

Keep the release directory replaceable and the state directory outside it.
`start` runs in the foreground; stop it with SIGTERM (Erlang distribution is
off, so `stop`/`remote` do not exist).

## Projects

The hub handles the common case. Use explicit registration for a project outside
it or with a narrower mount. `WORK_DIR` must be an existing absolute path inside
the daemon's namespace; a newly started container can take a few seconds to bind
its socket.

```bash
# checkout (needs mix deps.get && mix compile once)
mix cad.register "My Project" my-project "$HOME/code/my-project"

# container
docker exec cadence-daemon bin/cadence_daemon eval \
  'IO.inspect(Cadence.Daemon.Release.register("My Project", "my-project", "/home/you/code/my-project"))'

# compose
docker compose -f docker-compose.daemon.yml exec daemon \
  bin/cadence_daemon eval \
  'IO.inspect(Cadence.Daemon.Release.register("My Project", "my-project", "/home/you/code/my-project"))'
```

The same call is `POST /projects` on the daemon socket. Registration starts the
watcher; the first node appears after the next file change plus
`CAD_WATCH_DEBOUNCE_MS` of quiet (default 30 minutes; each project has its own
timer and nested directories share it). On startup, rehydrated projects compare
the working tree with the session node and commit one node immediately when
they differ, capturing edits made while the daemon was down (a restart during a
pending debounce is covered the same way).

## Server connection

The daemon dials out; no port is published. Sync settings, TLS trust, state, and
watcher tuning are in [`.env.daemon.example`](.env.daemon.example).

- A remote server or Tailscale/LAN address needs no Docker network flag.
- A server in another container on the same machine needs that network and
  service name; see
  [TROUBLESHOOTING.md](TROUBLESHOOTING.md#daemon-cannot-reach-the-server).
- The state directory and project directories must be mounted at their real
  absolute paths; SQLite stores those paths.
- Mint or revoke daemon tokens at `/auth/tokens/new` and `/account`. Tokens are
  shown once and stored as a hash by the server.
- If the server's public origin differs from its sync address, keep using the
  private sync address; proposal links still use the public origin
  ([DEPLOY.md](DEPLOY.md)).

## Neovim

Install the repository with lazy.nvim (or any plugin manager, plus
`plenary.nvim`):

```lua
{
  "vyynl/cadence",
  dependencies = { "nvim-lua/plenary.nvim" },
  config = function() require("cadence").setup() end,
}
```

The socket resolves as `setup({socket_path})` → `$CAD_STATE_DIR/daemon.sock` →
`~/.local/state/cadence/daemon.sock`, so bind-mount the state directory to reach
it from the host container. Full plugin commands and configuration are in
[`cadence.nvim/README.md`](cadence.nvim/README.md).

## Terminal UI

`mix cad.tui` is a pure socket client; the daemon must already be running.

```bash
mix cad.tui
mix cad.tui --project my-project
mix cad.tui --socket /run/cadence/daemon.sock --refresh 2000
```

| Key | Action |
|---|---|
| `h` `j` `k` `l` / arrows | Move through the DAG |
| `Enter` | Switch the session pointer to the selected node |
| `s` | Spawn a session from the current node |
| `u` | Union mode: `Enter` toggles a parent, `S` submits, `Esc` cancels |
| `p` | Proposals list; `y` copies the URL (OSC 52) |
| `d` / `D` | Node diff / docs diff |
| `J` / `K` | Scroll the diff |
| `g` | Queue docs sync for the selected node |
| `r` | Refresh |
| `?` | Help |
| `q` / `Esc` | Quit / close an overlay |

From a release:

```bash
bin/cadence_daemon eval 'Cadence.Daemon.TUI.main()'
docker compose -f docker-compose.daemon.yml exec daemon \
  /app/bin/cadence_daemon eval 'Cadence.Daemon.TUI.main()'
```

## Troubleshooting

- **Not syncing:** check reachability from the daemon's network namespace,
  token validity, and that sync is not disabled in `.env.daemon`. If a node
  was isolated after a permanent 413/422, fix the server/proxy limits and clear
  the backoff with `POST /sync/retry` on the daemon socket (`{}` for all
  projects, or `{"project_id":"…"}`); oversized nodes now upload objects in
  batches/chunks and push metadata-only.
- **`Unknown CA` / TLS error:** point `CAD_SYNC_CA_FILE` at the trusted CA or
  see [TROUBLESHOOTING.md](TROUBLESHOOTING.md#daemon-logs-unknown-ca-or-gets-a-403).
- **Auth failures:** mint a new token and restart the daemon; revoke old tokens
  at `/account`.
- **Watcher missing deps:** `fs_inotify` needs `inotifywait` (`inotify-tools`,
  included in the image); host installs can use `fs_poll`.

## See also

- [`DEPLOY.md`](DEPLOY.md) — the server to sync to.
- [`cadence.nvim/README.md`](cadence.nvim/README.md) — Neovim commands and picker.
- [`README.md`](README.md) — project overview and quick start.
