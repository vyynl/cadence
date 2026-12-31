# Architecture

Cadence is an Elixir umbrella with three apps, plus browser assets and a Neovim
plugin:

| Component | Responsibility |
|---|---|
| `cadence_shared` | Schemas, sync protocol types, `GitStore`, public-content redaction, LLM client and prompts |
| `cadence_daemon` | Watcher, commit/doc queues, SQLite, local Git store, hub, Unix-socket API, sync client, TUI |
| `cadence_server` | Phoenix/LiveView UI, Ash authentication, PostgreSQL, server Git store, meld/union pipeline, Docker actions |
| `cadence_server/assets` | Tailwind CSS 4 + DaisyUI 5 source and esbuild JS bundles (generated CSS/JS is git-ignored) |
| `cadence.nvim` | Neovim DAG picker and `:Cad*` commands over the daemon socket |

```mermaid
flowchart LR
    NV["Neovim plugin / TUI"] <-->|"Unix socket"| D["Daemon (local)"]
    WD["Project working tree"] -->|"file changes"| D
    D --> DB[("SQLite metadata")]
    D --> LG[("Local Git store")]
    D -->|"HTTPS sync: push and pull"| S["Server"]
    S --> PG[("PostgreSQL")]
    S --> SG[("Server Git store")]
    S --> ACT["Docker action runner"]
    B["Browser: portfolio, project, review"] <--> S
    S -.->|"optional"| LLM["OpenAI-compatible LLM"]
```

## DAG and sessions

A **node** is an immutable snapshot: one Git commit plus metadata (`parents`,
flags, pinned bit, message, timestamps, docs state). Flags are `functioning`,
`in-progress`, `broken`, and `sandbox`; imported nodes also carry `imported`
provenance. There are no branches.

A user's position is a per-user, per-project **session pointer** plus an
`active_heads` set, synced across machines. A fork is just another child of a
parent. A meld has 2–8 parents.

## Daemon

The daemon watches registered project directories (or a **hub** whose direct
children auto-register), debounces edits into commits (30-minute per-project
default; rehydrated projects reconcile the working tree on startup), and keeps
the Git objects and SQLite metadata locally. It imports existing Git history
when a project is imported (preserving SHAs, parents, authors, and merges;
imported nodes get the `imported` flag). A docs queue can create follow-up
documentation nodes when an
LLM is configured. Commits, spawns, and switches never require the server.

## Sync and proposals

The daemon dials out; the server never connects to a working tree. Push is
parents-first, idempotent by node UUID, and bounded by encoded byte budget with
cross-node object dedupe. Pull returns nodes newer than the server's `nodes.seq`
cursor. Preferences are last-write-wins by `preferences_updated_at`; `pinned` is
server-authoritative.

A **meld** is computed server-side: a deterministic union over 2–8 parents, with
the LLM called only for conflicting paths. It becomes a pending proposal, never
a node, until a human approves it. Approval attaches the result with the
`in-progress` flag, never `functioning`. Imported Git merges are the exception:
an owner may push them with their original parents.

## Server and web UI

The public surface is the portfolio dashboard (`/`), project overview and
repository browser (`/p/:slug`), paged history, public proposal links, and the
review/run/account pages. The server renders snapshots read-only from its Git
store and never trusts raw user HTML.

- **Portfolio** — Spotlight over site-admin-starred projects with short primers
  and real recent-node charts, an activity-ordered index of every public
  project, dark-default persisted light/dark theme, and View Transition
  navigation.
- **Dashboard Config (Portfolio Studio)** — admin-only `/account/portfolio`
  (site-admin flag on `users`) backed by singleton JSONB `portfolio_settings`:
  curated/custom palette, dynamic logo and favicon, branding copy, profile
  picture upload/link/crop, a block catalog (Bio, automated Stats/Recent
  activity, Markdown Note variants), and whole-box drag/link rows with live
  preview. Defaults preserve the existing dashboard; public content stays
  read-only.
- **Global search** — header finder (`GET /search/suggest`, `/` or ⌘K) grouping
  fuzzy-ranked projects, redacted session nodes, preview-snapshot paths and
  contents, and language filters (`lang:<slug>`). Content hits come from the
  preview snapshot only after the full quarantine scan; sensitive paths and
  binaries are skipped and snippets use redacted text, with an in-process
  snapshot-index cache.
- **Project workspace** — primer under the title (owner/trusted editing,
  max 240 chars), site-admin star toggle opposite the title for the dashboard
  Spotlight, expanded members panel alongside the full-width horizontal
  read-only session strip (depth left-to-right, siblings in lanes) with the
  truncation banner above the row, a full-width preview pane, repository
  tree/file view, rendered READMEs and Markdown files, and paged history.
- **Markdown** — sanitized `MDEx` rendering with raw HTML disabled; clicked
  Markdown files, READMEs, and portfolio Note blocks use the same pipeline.
  Fenced code blocks are syntax-highlighted server-side with MDEx’s Lumis
  engine using light/dark `light-dark()` styles.
- **Motion and shell** — shared Phoenix components, Tailwind/DaisyUI design
  system, dark-default theme with an accessible persisted light/dark toggle,
  single global header search (no one-item Portfolio desktop nav; brand links
  home), responsive mobile tabs/drawer, and pointer-origin page/local-region
  blooms honoring `prefers-reduced-motion`. Token pages are script-free and
  stay on the dark default; CSP keeps `script-src 'self'`.
- **Review and runs** — project tabs gate Reviews and Runs by membership and
  configuration; proposals expose diffs and approval actions; runs stream
  status and artifacts through the action runner.

## Auth and security

Accounts are operator-created; there is no public registration. Local passwords
use Argon2id and require TOTP, with ten one-use recovery codes. Browser sessions
are database rows storing hashed tokens (rotation, remember-me, logout
revocation, and a sudo window for credential changes). Passkeys/WebAuthn and
GitHub/Google OAuth are optional sign-in additions. Daemons use per-user
personal access tokens, stored only as hashes.

Public snapshots pass through secret scanning, redaction, and quarantine
controls. A quarantined snapshot shows a notice instead of its tree, README,
files, or content.

## Storage and actions

Both daemon and server write loose Git objects and pack v2/idx v2 files through
`Cadence.Shared.GitStore`; the server runs a verified background repacker.
PostgreSQL stores accounts, projects, nodes, proposals, incidents, runs,
portfolio settings, profile pictures (separate from `users`), and sync ledgers.
Docker actions are parsed from the snapshot’s
`actions/manifest.json` and executed by the server through an allowlisted
socket proxy, with bounded resources, captured logs, and artifacts in
`/data/artifacts`.

## See also

- [README.md](README.md) — overview and quick start.
- [DEVELOPMENT.md](DEVELOPMENT.md) — toolchain and tests.
- [DEPLOY.md](DEPLOY.md) — production layouts and operations.
