# Demo

A seeded, development-mode Cadence on <http://localhost:4000>: PostgreSQL plus a
`MIX_ENV=dev` server that migrates and seeds itself on boot. It is not a
deployment; use the production stack in [DEPLOY.md](DEPLOY.md) instead.

## Run it

```bash
docker compose -f docker-compose.demo.yml up -d --build
docker compose -f docker-compose.demo.yml logs -f server
```

The first build compiles the whole application (typically 10–15 minutes). Wait
for `Demo data ready`, then open <http://localhost:4000>. The demo and
production stacks both publish port 4000; stop one or change its port if both
run on the same host.

Sign in at `/sign-in` with `owner@demo.local` / `cadence-demo`, then enter the
TOTP code from:

```bash
docker compose -f docker-compose.demo.yml exec server mix cadence.totp --email owner@demo.local
```

Reset everything, including the database and Git store, with:

```bash
docker compose -f docker-compose.demo.yml down -v
```

## What to try

- **Portfolio** (`/`) — switch spotlight tabs, hover recent-node charts, and
  toggle the dark-default theme. Press `/` or ⌘K/Ctrl-K anywhere to open the
  global finder; search projects, sessions, file paths/contents, or
  `lang:elixir` and use the arrow keys plus Enter to jump.
- **Dashboard Config** (`/account/portfolio`, signed in as the demo owner) —
  change the palette/branding, upload or link and crop a profile picture, add
  Bio, Stats, Recent activity, or Markdown Note blocks from the block library
  (hover a variation button to preview it), drag blocks between rows, and watch
  the live preview before saving. Changes are live on `/` after **Save
  changes**; **Reset to defaults** restores the original dashboard.
- **Account profile** (`/account`) — manage the profile picture used by Bio
  blocks, including upload/link, click-to-crop/zoom, and removal.
- **Project overview** (`/p/cadence-demo`) — read the project primer under the
  title (owners/trusted can edit it), star/unstar the project for the dashboard
  Spotlight from the header as the demo owner (site admin), pan/scroll the
  horizontal session strip above the preview, select nodes, browse directories
  and files, and open any `.md` file to see rendered Markdown with
  syntax-highlighted fenced code.
- **History and review** — browse paged history, open the meld proposal, and
  inspect a run from the Runs tab.
- **Quarantine** — the demo includes a secret-tainted snapshot that shows the
  protected snapshot notice instead of content.

CI builds and boots this stack on pull requests and pushes to `master`:
[`demo-smoke.yml`](.github/workflows/demo-smoke.yml).

## See also

- [DEPLOY.md](DEPLOY.md) — the production stack.
- [README.md](README.md) — project overview and quick start.
