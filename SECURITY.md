# Security Policy

Cadence is local-first and self-hosted: a server stores code and can serve it
publicly, a daemon watches working trees and exposes a local Unix socket, and
the server can run Docker actions. Security reports are welcome and handled
privately.

## Supported versions

| Version | Supported |
|---|---|
| 1.x (current release: 1.1.0) | Yes |
| < 1.0 | No |

Fixes land on the latest 1.x release and `master`. There are no maintained
backport branches; include the commit SHA if you build from a commit.

## Reporting a vulnerability

**Do not open a public issue, discussion, or pull request for a vulnerability.**

Report privately through GitHub Security Advisories:

1. Open the repository on GitHub.
2. Go to **Security** → **Advisories** → **Report a vulnerability**.
3. Describe the issue in the advisory form.

If the advisory form is not yet available (private reporting not enabled), open
a public issue saying only that you need a private security channel. Do not put
details, payloads, or reproduction steps in it. There is no published security
email address; do not use addresses found in commit metadata.

## What to include

- **Component:** `cadence_server`, `cadence_daemon`, `cadence.nvim`, or
  `cadence_shared`.
- **Version and deployment:** release/commit, and whether it runs from a source
  checkout, daemon release, demo stack, or production Compose stack.
- **Relevant configuration:** `CAD_*` settings involved (secrets removed),
  especially public reachability, actions, and sync.
- **Minimal reproduction:** request/response, socket call, repository shape,
  proposal token, or command sequence.
- **Impact:** expected versus actual behavior and what an attacker gains.
- **Evidence:** logs or traces with tokens, cookies, `CAD_SECRET_KEY_BASE`,
  `CAD_LLM_API_KEY`, `CAD_AUTH_TOKEN`, and personal data redacted.
- **Credit and follow-up:** whether you want credit and can test a fix.

Never include live credentials. Rotate any token you suspect leaked. Revoke a
daemon token from **Daemon tokens** on `/account`; it is rejected on the daemon’s
next request (an open notification socket re-authenticates on reconnect).

## Scope

In scope:

- **Server UI and API:** public portfolio, project DAG/repository browser,
  global header search (`/search/suggest`) content/language indexing and
  redaction/quarantine boundaries, Markdown rendering and syntax highlighting,
  proposal/review/run pages, authentication, sessions, personal access tokens,
  passkeys/WebAuthn ceremonies and `passkeys.js`, Dashboard Config admin
  authorization, project primer editing and Spotlight star/unstar authorization,
  profile picture upload/link/crop and `/avatars/:user_id`,
  `/sync/*`, rate limits and body limits, meld/union pipeline, secret
  detection/quarantine/incidents, action runs and artifact downloads, and the
  Docker socket-proxy boundary.
- **Daemon:** Unix-socket API, file watcher, hub discovery, commit/doc queues,
  local SQLite state, and sync client.
- **Neovim plugin:** command handling and socket client.
- **Object store:** `Cadence.Shared.GitStore` and server `Storage` (loose and
  pack v2/idx v2 parsing/writing, deltas, indexes, cache, repacker), including
  path traversal, memory exhaustion, or object corruption from crafted repos.
- **Sync protocol:** project provisioning, push/pull, existence handshake,
  union submission, and conflict handling.

Out of scope:

- Issues requiring an already-compromised host account, root on the server, or
  control of the Docker daemon.
- Accepted advisories recorded by exact ID in `.mix_audit.ignore` and
  `apps/cadence_server/mix.exs`: hackney 1.25.0, assent 0.2.13, ex_aws 2.6.1,
  and idna 6.1.1. They are re-reviewed by 2027-02-11. Report them again only
  with a concrete exploit path through Cadence’s usage.
- Documented limitations that are deployment prerequisites rather than defects
  (for example action containers share the host user namespace and `/out` has
  no quota). See [CHANGELOG.md](CHANGELOG.md).
- Scanner output with no demonstrated impact.
- Content a user deliberately commits to their own repository; secret scanning
  and quarantine are mitigations, not a guarantee.

## Disclosure

Reports are triaged in order received; there is no formal response SLA and no
bug bounty. Please allow a reasonable window to ship a fix before publishing
details, and coordinate the disclosure date through the advisory. Advisories
record affected versions, the fix, and mitigations.

## See also

- [README.md](README.md) — project overview.
- [CHANGELOG.md](CHANGELOG.md) — release history and known limitations.
