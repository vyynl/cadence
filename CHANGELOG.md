# Changelog

Notable changes to Cadence. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- Incident review workspace: clicking an incident opens
  `/p/:slug/incidents/:incident_id`, a decision-capable page showing bounded,
  highlighted flagged-code excerpts for the target node snapshot or proposal
  result with default redaction and an explicit raw-value reveal, persisted
  live comment threads (`incident_comments`, 4,000-character plain-text cap),
  and Confirm/Disregard decisions (`incidents.resolution`). Disregarding a
  critical flag as false positive skips risk verification only for
  node/proposal secret or incomplete-scan findings, stores a redacted-evidence
  fingerprint, and can release scan quarantine only while all critical incident
  kinds for the node/proposal are false positive, none is open, and the
  fingerprint still matches current scanner evidence (scanner/cap changes
  re-quarantine); search, action staging, and approved meld nodes follow that
  release while normal redaction and sensitive-path filtering remain.
  Reviews, proposal review, and incident pages now require
  the decision-capable role (owner or trusted approver); viewers and plain
  trusted members no longer see Reviews or can open those routes, and revoking
  a grant fails closed on the next event. Existing project deletion also
  removes incident comments.
- Retroactive `CAD_IGNORE` filtering: daemons now report their normalized
  `CAD_IGNORE` patterns to the server during project provisioning, and the
  server stores a monotonic per-project union (`projects.ignore_patterns`).
  Matching basenames and `*`/`?` globs are treated as absent from every past
  node across repository trees/files/READMEs, global search, proposal results
  and integrity scans, meld parent walks, action staging, quarantine scans, and
  the authenticated raw view — even though immutable snapshots are not
  rewritten. Adding a pattern to the daemon config and restarting/syncing
  retroactively hides those files from already-published history; removing a
  pattern does not restore them. Pre-existing open critical incidents still
  require explicit resolution, whose re-scan now passes when only ignored paths
  were risky. No new environment variables.
- Project visibility and deletion: projects now have a `visibility`
  (`public` default or `private`) controlled by owners and site admins from the
  project header next to the primer and Star controls, with a private badge in
  the header metadata. Private projects are hidden from the anonymous
  portfolio, Spotlight, global finder, `/p/:slug` (including history and deep
  node routes), and public proposal links; project members and site admins can
  still browse them (including in the signed-in finder), and starring a private
  project does not expose it. Review and run LiveViews redirect as well when
  their project is deleted from another session. Owners
  and site admins also get a danger-zone **Delete project** card at the bottom
  of the project Overview tab with typed-slug confirmation: it transactionally
  removes project-owned rows, cleans up stored Git objects, action artifacts/run
  staging, and caches, redirects connected viewers to `/`, and records a
  tombstone so a daemon holding the deleted project ID receives `410 project
  was deleted` instead of resurrecting it. The freed slug can be reused by a
  new project.
- Portfolio Studio block library: add and remove optional blocks with
  variants — **Bio** (Portrait card, Compact row, Text only), **Automated
  Portfolio stats** (Stat cards, Inline metrics), **Automated Recent activity**
  (Timeline list, Card grid), and **Note** (Bordered card, Plain text; rendered
  as sanitized Markdown with raw HTML disabled and Lumis code highlighting) — up to
  12 instances with stable generated IDs, per-instance fields, live preview,
  and backward-compatible JSONB settings. Each block-library variation has a
  CSS-only animated wireframe preview on hover/focus before adding (no external
  GIFs/assets; motion respects `prefers-reduced-motion`).
- Profile pictures: upload PNG/JPEG/WebP (magic-byte validated, 2 MB fixed cap,
  stored outside the `users` row) or link an `https://` image from **Account →
  Profile picture** or the Portfolio Studio panel. Clicking the picture opens a
  crop dialog to drag/move it around the frame and zoom (saved focal point and
  1–3× zoom applied to the Account preview, Studio preview, and Bio blocks).
  Avatars are served from `/avatars/:user_id` with `nosniff`; Bio blocks use
  the account picture by default, or a per-block HTTPS URL/no photo. No new
  environment variables or external assets.
- Portfolio Studio (admin-only `/account/portfolio`): singleton
  `portfolio_settings` JSONB row, `users.site_admin` access (first account and
  the earliest existing account are promoted; demo owner is an admin), four
  curated palettes plus a validated custom `#rrggbb` RGB picker, palette-driven
  logo and dynamic `/favicon.svg`/`/favicon.ico`, configurable site title and
  banner copy, and draggable dashboard block rows with stable IDs that can be
  linked into shared equal-width/equal-height flow rows. Includes a live
  preview, save/reset, keyboard controls, reduced-motion behavior, and per-event
  admin checks. Default settings preserve the existing dashboard; public
  portfolio node excerpts stay redacted, CSP remains `script-src 'self'`,
  token pages stay script-free, and no external assets or env vars were added.
- Complete web UI overhaul: Tailwind CSS 4 + DaisyUI 5 design system, esbuild
  bundles via hex tasks (no Node/npm), responsive shell with global header
  search/user menu, project/account tabs, mobile bottom tabs and More drawer,
  persisted light/dark theme with View Transition wave, shared
  toasts/cards/skeletons/pagers, and restyled portfolio, history, project
  DAG/repository, review, run, auth, account, token (script-free), and error
  pages. Motion honors `prefers-reduced-motion`.
- Project-focused portfolio: spotlight switcher with real recent-node charts
  (neutral theme-aware curves, branch lanes, tooltips, connected-edge hover,
  direct node links), activity-ordered cards with whole-card targets, and the
  header finder for fuzzy project/session/content/language lookup.
- Project workspace: full-width horizontal side-scrolling session strip above
  the preview with neutral edges, node/file/breadcrumb patches accelerated to
  local region blooms with smooth height/scroll easing (including async
  History/run pagination), and immediate pane swaps. Clicked Markdown files
  render through the same sanitized MDEx pipeline as READMEs; fenced code
  blocks are highlighted server-side by MDEx’s Lumis engine with light/dark
  themes (`lumis_wasm_*` parsers: common bundle plus Lua and Mermaid).
  Script-free token pages and CSP (`script-src 'self'`) are preserved.
- Browser asset commands: `mix assets.setup`, `mix assets.build`, and
  `mix assets.deploy`; generated CSS/JS under `priv/static/{css,js}/` are
  git-ignored and built by CI, Docker images, and the documented gate.
- Project hub: a projects root auto-registers direct child directories; Git
  children import history and plain directories get one snapshot; imported
  nodes carry the `imported` flag and project/portfolio badges. Hidden entries
  and overlapping paths are skipped.
- Daemon `setup` validates the server connection while prompting, stores an
  optional LLM configuration, and supports private CA bundles and verification
  control for the sync client and notification socket.
- `CAD_SESSION_COOKIE_SECURE` controls where session/remember-me cookies are
  marked `Secure`, allowing public links with private LAN/Tailscale sign-in.
- `scripts/cadence-up.sh`: idempotent container flow that sets up, starts or
  reuses the daemon, registers a project, and reports the connection.
- Byte-bounded daemon sync push batches with cross-node and cross-clump object
  dedupe, plus 413 short backoff and actionable logs (`CAD_SYNC_PUSH_MAX_BYTES`,
  default 32 MiB).

### Changed

- The member review page now opens directly on the changed code: a changed-file
  list sits beside the selected file's bounded line-level diff with old/new
  line numbers, highlighted added/deleted rows, and automatic scroll to the
  first change (or `?file=path&line=N`). Decision controls appear above the
  workspace, and signed-in project members opening a shareable
  `/proposals/:token` link are redirected to the review workspace; anonymous
  visitors and non-members keep the path-only public page. Sensitive paths,
  quarantined/isolated results, ignored paths, binary files, and oversized
  diffs stay hidden or truncated under the existing scan/file caps. No new
  environment variables or schema changes.
- The daemon's default auto-commit debounce is now 30 minutes
  (`CAD_WATCH_DEBOUNCE_MS=1800000`; still per-project and configurable). On
  startup, each rehydrated project compares its working tree with its session
  node and commits one node immediately when they differ, so edits made while
  the daemon was stopped — or lost with a pending debounce — are captured
  without waiting for another file change.
- Spotlight switches keep the circular View Transition bloom and now ease the
  live block's height over the same 560ms timing, so the page below moves
  smoothly instead of jumping when switching between shorter/taller projects.
- Project primers and curated Spotlight: projects now have a short description
  (1–2 sentences, max 240 characters) shown under the project title and in the
  dashboard Spotlight, editable by owners/trusted members from the project
  header. Site admins get a star toggle opposite the project title to add or
  remove a project from the Spotlight; existing projects were backfilled as
  starred and new projects opt in. The members panel is always expanded and
  stretched to the row/graph height, and the graph truncation banner sits above
  the shared members+graph row.
- Web UX pivot: the one-item desktop **Portfolio** nav was removed (the brand
  logo is the home link; the mobile bottom bar keeps a Home tab), and a global
  header search combobox now ranks projects, redacted session nodes, preview-
  snapshot file paths/contents, and languages via `/search/suggest` with
  `/` and ⌘K/Ctrl-K shortcuts, keyboard navigation, and redacted/quarantine-safe
  snippets. The project home now puts a full-width horizontal, side-scrolling
  session strip above a full-width preview pane (depth left-to-right, siblings
  in lanes, selected node centered, vertical wheel mapped to horizontal scroll)
  instead of the 25/75 left rail, matching the dashboard node charts.
- The web UI defaults to dark mode, including script-free token pages; an
  explicit light or dark choice still persists in local storage. README
  screenshots were refreshed in dark mode, and the Portfolio Studio walkthrough
  is now a 25 fps animated WebP (`.github/assets/studio-ux.webp`) instead of a
  low-framerate GIF.
- The README quick start now opens with a copy-paste Docker Compose stack that
  pulls the published server image, generates secrets into a volume, migrates
  the database, bootstraps the first admin, and prints the first-admin password.
- Portfolio Studio layout editing uses natural whole-box drag and drop:
  dropping onto a block links/reorders it in that row, and dropping into the
  gap drop zones gives it its own row. Dragging near the bottom edge or into
  the sticky top bar (Account / Dashboard Config / Security keys tabs)
  auto-scrolls the page continuously even while the cursor is held still; the
  account tab formerly labelled “Portfolio” is now “Dashboard Config”. The
  drag-handle icon, Up/Down buttons, and Link/Unlink buttons were removed;
  block rows support equal-width linked columns beyond two blocks.
- Portfolio Studio shows **Save changes** at both the top and bottom of the
  editor and clarifies that **Site title** controls the public browser-tab
  title while **Banner title** controls the large page heading.
- Web typography uses one UI sans; Cascadia Mono is reserved for Markdown code
  and direct views of non-Markdown repository files. Clicked Markdown files are
  rendered prose, not source.
- Navigation uses cross-document View Transitions with the old page pinned
  until the circular reveal completes, inline critical transition CSS in
  `<head>`, and `vt-arrival` to avoid intro replays. Firefox/Zen now runs the
  same reveal without a blank/dark flash.
- Daemon quickstart is remote-first; same-machine server networking and exact
  mount-path rules are documented separately.
- Root documentation rewritten as concise, task-oriented guides. The published
  surface remains the root `*.md` files plus `examples/`; env descriptions live
  only in `.env.example` and `.env.daemon.example`. README screenshots refreshed
  with the portfolio dashboard (including the “Powered by Cadence” footer),
  the new **Dashboard Config** screen, a 25 fps animated WebP walkthrough
  (profile crop, palette switch, block hover preview, Bio add/drag, save/public
  update), the
  updated project overview (including highlighted Markdown code). The README
  now focuses on the web UI; the old Neovim sync capture was removed. Demo,
  architecture, deployment, security, and development docs cover Dashboard
  Config, block variants, profile picture upload/crop, and sanitized Note
  Markdown.

### Fixed

- Portfolio recent-node charts now select a connected ancestor window from a
  tip and lay nodes out topologically (timestamp only breaks unrelated ties),
  so imported histories with tied or inverted author timestamps no longer draw
  backwards segments, crossing arcs, or disconnected dots.
- Secret assignment detection also catches underscore-prefixed env keys
  (`OPENAI_API_KEY=`, `DATABASE_PASSWORD=`, `AWS_SECRET_ACCESS_KEY=`),
  `sk-proj-*` keys, and quoted passphrases containing spaces, while narrowing
  placeholder suppression to exact fixtures and `password<digits>` shapes so
  plausible values like `client-secret-2026` still quarantine. `.env` filename
  matching covers variants such as `prod.env.local` and `app.env.bak`.
- Review workspace follow-ups: line diffs redact secrets on the removed parent
  side as well as the result side, `review_diffs` fails closed while isolated,
  private projects hide public links, `?public=1` gives members the explicit
  public view instead of redirecting back, and a revoked approver's click
  refreshes the page and removes the decision controls.
- Generic secret assignment detection now catches quoted values with
  punctuation or no digits, unquoted base64-like values, and JSON-style quoted
  keys, while still ignoring code references (`System.get_env(...)`,
  `proposal.token`) and whole-value placeholders only (a real value containing
  a word such as `test` is not suppressed). `.env` filename matching also
  covers variants such as `prod.env.local` and `app.env.bak`.
- Secret quarantine false positives no longer flood pushed nodes with
  `secret_detected` incidents: `secrets.ex`/`credentials.lua`/`secrets.md`
  source and docs files are no longer treated as sensitive paths while
  `*.env` files (including `llm.env`, `secrets.env`) are hidden, generic
  assignments require literal mixed letter/digit values and ignore code
  references such as `System.get_env(...)`/`proposal.token`, and obvious
  placeholder fixtures (sequential/demo tokens, `AKIA...EXAMPLE`, short test
  private keys, `password123`/`correct-horse-battery` examples) are ignored.
  `Cadence.Server.Release.recheck_incidents/0` re-scans open critical push-scan
  incidents with the current rules and project ignore patterns, automatically
  resolving incidents whose snapshot now scans clean (`resolved_by = nil`);
  still-risky snapshots stay open. No schema or environment changes.
- Background sync requests now default to a 120 s timeout (previously 5 s), so
  initial history imports pushing large batches (up to 32 MiB) no longer time
  out on the client while the server is still uploading/processing them.
- Syncing imported Git history no longer returns HTTP 500 when a commit message
  exceeds 255 characters; server `nodes.message` is now unbounded `text`
  (`20261231008000_widen_node_message_to_text`).
- Daemon sync persists the server's `410 project was deleted` provisioning
  refusal, short-circuits further provision calls, and skips the project in the
  sync worker until an explicit wake or `POST /sync/retry` clears the marker.
- Daemon sync no longer wedges on oversized requests or imported Git tree
  modes. `GitStore` validates standard Git tree modes (`100755` executable,
  `120000` symlink, `160000` gitlink) and diffs skip submodule gitlinks.
  Rejected push clumps shrink and retry within the pass; a single oversized
  node uploads its missing objects through `POST /sync/objects` (complete
  batches plus numbered chunks reassembled and validated server-side under
  `CAD_SYNC_MAX_OBJECT_BYTES`) and then pushes metadata-only. `POST
  /sync/retry` on the daemon socket clears pending failure backoff and wakes
  sync after a server/proxy fix. `CAD_IGNORE` entries now also accept basename
  globs (`*`, `?`), so generated files such as `*.db*`/`erl_crash.dump` can be
  excluded from snapshots.
- Commit-message diffs are now capped to `CAD_LLM_DIFF_MAX_BYTES` in total
  (previously the cap applied per file, allowing multi-megabyte prompts on large
  commits), and non-UTF-8 file paths/content are replaced so the prompt is
  always valid JSON/UTF-8.
- The Portfolio Studio live preview now sticks below the full multi-row site
  header (measured dynamically) and scrolls within the viewport instead of
  clipping its preview chrome underneath the header.
- The account-menu Sign out control keeps its icon and label inline like the
  other menu entries.
- `scripts/cadence-up.sh` accepts projects mounted through a parent directory
  and prints the public page link from the server’s public origin.
- Daemon helpers report `cadence daemon unreachable at <path>` instead of
  crashing when the socket is missing or not yet listening.
- Cross-document and local-region transitions no longer snap scroll to top,
  overlap/ghost panes, or clip late async results.
- `/health` and migration/bootstrap failures now surface clear next steps in
  troubleshooting and logs.

### Security

- Updated `ash` to 3.43.2, `phoenix` to 1.8.19, `phoenix_live_view` to 1.2.18,
  `plug` to 1.21.0, `postgrex` to 0.23.1, `mdex` to 0.16.1 with explicit
  `mdex_native` 0.5.1 parser, `ecto`/`ecto_sql` to 3.15.0, `ecto_sqlite3` to
  0.27.0, and the remaining flagged transitives (`ash_authentication`,
  `ash_phoenix`, `ash_postgres`, `ash_sql`, `decimal`, `hpax`, `mint`,
  `yaml_elixir`) to patched releases. The remaining `hackney`, `assent`,
  `ex_aws`, and `idna` advisories are accepted by exact advisory ID; rationale
  and re-review date are in `.mix_audit.ignore` and [SECURITY.md](SECURITY.md).

## [1.1.0] - 2026-11-18

Turnkey self-hosting, operator-created accounts with mandatory TOTP, passkeys,
Git import, a daemon terminal UI, and daemon-token management. Upgrade the
server image and the daemon together, and run the daemon migration once.

### Added

- Daemon token management: `/account` lists the signed-in account's personal
  access tokens (name, created, expiry) and revokes one on confirmation. A
  revoked key is rejected by `/sync/*` on its next request and by the
  notification socket on its next connection, so no SQL is needed to retire a
  leaked token.
- Git repository import: `mix cad.import` preserves original commit SHAs,
  parents (including merges), author timestamps, tags, and provenance, and
  pushes the imported DAG through the normal node API. Owner-only multi-parent
  push; paged public History.
- WebAuthn/passkeys: registration and sign-in, `/account/security` credential
  management, per-IP ceremony limits, and a `secure` production cookie.
- Local accounts: operator-created Argon2id passwords, mandatory TOTP with ten
  recovery codes, and database-backed browser sessions with rotation,
  remember-me, logout revocation, and a sudo window.
- Turnkey self-hosting: the compose stack generates its secrets, creates the
  first admin from a one-shot `bootstrap` service, and bundles Caddy under the
  `tls` profile. Root `lua/` and `plugin/` shims make the monorepo installable
  with lazy.nvim, Packer, vim-plug, and mini.deps.
- Docker Hub mirror: `publish-dockerhub.yml` republishes both images
  (`vyynl/cadence`, `vyynl/cadence-daemon`) with the GHCR tag set once
  `DOCKERHUB_USERNAME` and `DOCKERHUB_TOKEN` are configured. GHCR stays
  canonical, and the job skips with a notice while the secrets are absent.
- Terminal UI: `mix cad.tui` (and `Cadence.Daemon.TUI.main/1` from a release)
  drives the daemon over its Unix socket with DAG navigation, switch, spawn,
  union, proposals with OSC 52 URL copy, node/docs diffs, and docs sync. It is a
  pure socket client, so it works over SSH and needs no Neovim.

### Changed

- Minting a daemon token at `/auth/tokens/new` now requires the sudo window,
  like other credential changes: a minted token outlives browser sessions and
  password resets, so a stale session re-authenticates first.
- `CAD_DEMO_AUTH` and the compile-gated demo password strategy are retired.
  Password login is part of every build.
- A successful OAuth callback returns to the stored local `return_to` or `/`,
  no longer always to the token page.
- Existing browser sessions are invalidated once by the session rebuild, so
  every user signs in again after upgrading.

### Removed

- `bcrypt_elixir` is no longer a direct dependency; Argon2id is the password
  hash.

### Upgrade notes

- Pull the new server image and rebuild or pull the daemon release on each
  machine. The sync protocol is unchanged, so a 1.0.0 daemon keeps syncing to a
  1.1.0 server; the one ordering rule is that a TUI must not be newer than the
  daemon it connects to ([DAEMON.md](DAEMON.md)).
- Run the daemon migration once after upgrading
  (`bin/cadence_daemon eval "Cadence.Daemon.Release.migrate()"`, or
  `mix ecto.migrate -r Cadence.Daemon.Repo` from a checkout). It is safe to
  repeat.
- Re-run the demo stack with `--build`; the removed `CAD_DEMO_AUTH` variable is
  now ignored, so an old value is harmless but no longer needed.
- There is no destructive schema change in this release, but back up
  `CAD_STATE_DIR` and the Postgres volume before any upgrade.

### Known limitations

- Conflict-bearing melds and doc generation have not been smoke-tested live
  against a real `CAD_LLM_API_KEY`; conflict-free unions skip the model.
- Web review of generated docs is still deferred; the web UI shows a read-only
  docs badge.
- Action logs are captured after the container exits; there is no live stream.
- Each repack run adds a pack; there is no multi-pack index or consolidation.
- Docker Hub mirrors need `DOCKERHUB_USERNAME` and `DOCKERHUB_TOKEN`. GHCR is
  canonical, and CI publishes on `master` and `v*` tags.
- There is no WAF or bot protection in the app, and no `burrito` single-file
  daemon artifact. Image publishing remains operator-side for forks.

## [1.0.0] - 2026-11-11

The planned build order (spec Phases 1-8) is complete. This is the first
release whose contract is considered stable; remaining items are optional and
listed under Known limitations.

### Added

- **Daemon**: per-OS watcher backends with debounced auto-commits and a
  serialized queue per project; a Git object store with pack v2 reads and
  writes; optional AI commit messages and doc automation with rate limits and
  background retries; a Unix-socket API for the DAG, spawn/switch, unions, and
  docs; background sync with parent-first pushes and an existence handshake;
  `mix cad.*` tasks and a `cadence_daemon` release with ERTS bundled and Erlang
  distribution off.
- **Server**: Phoenix 1.8 / LiveView portfolio, full DAG, repository browser,
  and sanitized README rendering; proposals and incidents with integrity
  checks, quarantine, and verify-before-resolve; the meld pipeline
  (deterministic union, conflict-only model calls, strict parsing, materialized
  result, pending proposal); sandboxed Docker actions through an allowlisted
  socket proxy; pack-aware storage with a verified background repacker.
- **Neovim plugin**: `:CadOpen`, `:CadSpawn`, `:CadSwitch`, `:CadUnion`,
  `:CadProposals`, `:CadDocSync`, `:CadDocDiff`, the DAG picker, and hover
  diffs.
- **Demo stack**: one command gives a seeded, browsable dev-mode server.
- **Editor independence**: nodes come from the daemon's watcher, so any
  process writing inside a registered directory produces history.
- **CI**: one merge gate covering format, dev and prod compiles, tests, the 80%
  per-app coverage floor, Hex retirement and unused-lock checks, Sobelow,
  dependency CVEs, and a fail-closed advisory-database check.

### Upgrade notes

- Back up `CAD_STATE_DIR` before upgrading the daemon: the SQLite schema is not
  purely additive (`Project.actions_manifest` is dropped). Roll the release and
  the database back together.
- Run the daemon migration once after upgrading
  (`bin/cadence_daemon eval "Cadence.Daemon.Release.migrate()"`, or
  `mix ecto.migrate -r Cadence.Daemon.Repo` from a checkout). A boot on an
  unmigrated database is safe but syncs nothing.
- Rebuild the server image so it picks up the shared `config/runtime.exs` split;
  the daemon release no longer requires the server's prod variables.
- The daemon release is built per OS and architecture (`exqlite` ships a
  precompiled NIF). Linux needs `inotifywait` from `inotify-tools`, or set
  `CAD_WATCH_BACKEND=fs_poll`.

### Known limitations

- Conflict-bearing melds and doc generation have not been smoke-tested live
  against a real `CAD_LLM_API_KEY`; conflict-free unions skip the model.
- Web review of generated docs is deferred; the web UI shows a read-only docs
  badge.
- Action logs are captured after the container exits; there is no live stream.
- Each repack run adds a pack; there is no multi-pack index or consolidation.
- There is no WAF or bot protection in the app. Keep it behind normal edge
  protection if exposed publicly.
- Image publishing is operator-side; CI runs the merge gate but does not publish
  images. The actions volume must be size-limited by the operator.
- A `burrito` single-file daemon artifact is not implemented.

## See also

- [README.md](README.md): what Cadence is.
- [SECURITY.md](SECURITY.md): supported versions.
