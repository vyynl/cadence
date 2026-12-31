# Development

## Toolchain

Elixir `~> 1.20` on OTP 29 — the pair used by CI and
[`docker/Dockerfile`](docker/Dockerfile). Docker is only needed for the test
database and local stacks; `mix deps.get` runs from the umbrella root.

```bash
mix deps.get
mix assets.setup   # once per checkout: fetch pinned Tailwind/esbuild binaries
```

No Node/npm toolchain is used. CSS and JS are built in
`apps/cadence_server/assets/` with Tailwind CSS 4, DaisyUI 5, and esbuild via
hex tasks. Generated files under `apps/cadence_server/priv/static/{css,js}/`
are git-ignored; never edit them directly.

```bash
mix assets.build   # after changing assets/ or HEEx templates
```

## Tests

Server tests need PostgreSQL on `localhost:55432` (matching
`config/test.exs`):

```bash
docker run --rm -d --name cadence-test-pg \
  -e POSTGRES_PASSWORD=postgres -e POSTGRES_DB=cadence_test \
  -p 55432:5432 postgres:16-alpine
```

```bash
mix test                              # whole suite
(cd apps/cadence_shared && mix test)  # one app
mix test --cover                      # 80% floor per app
```

`credo` and `dialyzer` are not configured in this umbrella. CI also runs Hex
advisory checks, `mix deps.audit --ignore-file .mix_audit.ignore`, and Sobelow
(`cd apps/cadence_server && mix sobelow --exit medium`).

## Merge gate

The documented local gate matches CI’s compile/test path:

```bash
mix assets.setup &&
mix assets.build &&
mix format --check-formatted &&
mix compile --warnings-as-errors &&
MIX_ENV=prod mix compile --warnings-as-errors &&
mix test
```

## Local stacks

```bash
docker compose -f docker-compose.demo.yml up -d --build
```

Seeded server on <http://localhost:4000>; credentials, TOTP command, and tour
are in [DEMO.md](DEMO.md). For a daemon against it, see
[DAEMON.md](DAEMON.md):

```bash
cp .env.daemon.example .env.daemon
docker compose -f docker-compose.daemon.yml run --rm daemon \
  bin/cadence_daemon eval "Cadence.Daemon.Release.migrate()"
docker compose -f docker-compose.daemon.yml up -d
```

## Source map

| Path | Contents |
|---|---|
| `apps/cadence_shared/` | schemas, sync protocol, `GitStore`, public-content filtering, LLM client/prompts |
| `apps/cadence_daemon/` | watcher, commit/docs queues, SQLite repo, release helpers, and `mix cad.*` tasks |
| `apps/cadence_server/` | Phoenix/LiveView UI, Ash auth, server repo, meld pipeline, actions, **web assets** |
| `cadence.nvim/` | Neovim plugin (Lua); root `lua/` and `plugin/` are plugin-manager shims |
| `docker/`, `docker-compose*.yml`, `examples/` | server/daemon images and stack variants |
| `scripts/` | helper scripts (`cadence-up.sh`, agent setup) |

## Conventions

- Use `Cadence.Shared.GitStore` for Git object operations; do not shell out to
  `git`.
- Configuration is read from `CAD_*` variables in `config/runtime.exs` or the
  env references; do not add hardcoded deployment config. Env descriptions live
  only in [`.env.example`](.env.example) and
  [`.env.daemon.example`](.env.daemon.example).
- Keep `cadence_shared` free of Phoenix/Postgres/daemon-only dependencies.
- Token pages stay script-free; CSP stays `script-src 'self'`.
- The published documentation surface is the root `*.md` files plus `examples/`;
  keep links, screenshots, and env references in sync. The Neovim plugin has
  pure-Lua specs:

```bash
for spec in cadence.nvim/spec/*_spec.lua; do nvim --headless -l "$spec"; done
```

## See also

- [ARCHITECTURE.md](ARCHITECTURE.md) — system overview.
- [README.md](README.md) — project overview and quick start.
