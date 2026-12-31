# cadence.nvim

Neovim front-end for the Cadence daemon: a DAG picker plus `:Cad*` commands
over the daemon’s Unix socket.

## Requirements

- Neovim 0.9+
- [plenary.nvim](https://github.com/nvim-lua/plenary.nvim)
- `curl` on `PATH`
- A running Cadence daemon ([DAEMON.md](../DAEMON.md))

## Install

The repository root exposes the standard `lua/` and `plugin/` entrypoints, so
install the repository itself. No separate plugin repo or build step is needed.

lazy.nvim:

```lua
{
  "vyynl/cadence",
  dependencies = { "nvim-lua/plenary.nvim" },
  config = function()
    require("cadence").setup({
      -- socket_path = "/custom/path/daemon.sock", -- optional
    })
  end,
}
```

Other managers: install `vyynl/cadence` with `nvim-lua/plenary.nvim` (for
example `Plug 'vyynl/cadence'`, or `add({ source = "vyynl/cadence", depends = { "nvim-lua/plenary.nvim" } })`),
then call `require("cadence").setup()` if your manager does not run `config`.

For local development, point the manager at `cadence.nvim/` directly. The
socket resolves as:

1. `setup({socket_path})`
2. `$CAD_STATE_DIR/daemon.sock`
3. `~/.local/state/cadence/daemon.sock`

## Commands

| Command | Action |
|---|---|
| `:CadOpen` | Open the DAG picker for the current project |
| `:CadSwitch` | Open the picker; `<CR>` moves the session pointer |
| `:CadSpawn [name]` | Spawn a `sandbox` child from the current node |
| `:CadUnion` | Open the picker in union mode (`<CR>` toggles selection; submit with `<C-s>`) |
| `:CadProposals` | List recent union proposals and copy the chosen public URL (or token offline) |
| `:CadDocSync [node]` | Trigger documentation automation |
| `:CadDocDiff [node]` | Show the documentation diff for the node |

## Picker

- `h` `j` `k` `l` / arrows move through the DAG.
- `<CR>` switches the session pointer to the highlighted node.
- Hovering shows committer, timestamp, flags, message, and a color-coded diff
  against the parent. `<Tab>` enters/leaves the panel to scroll long content.
- `q` / `<Esc>` close (or close the active overlay first).

The picker opens automatically when Neovim starts inside a registered project
directory (`auto_open = true`). The current project is matched by `cwd` against
registered `work_dir` values; start Neovim from inside the project.

## Configuration

```lua
require("cadence").setup({
  auto_open = true,
  graph = {
    width_ratio = 0.2,
    min_width = 20,
    max_width = 60,
    wrap_width = nil, -- wrap wide layers into sub-rows; nil scrolls instead
  },
})
```

## Development

Run the pure-Lua specs (no daemon needed) and syntax-check the Lua:

```bash
for spec in cadence.nvim/spec/*_spec.lua; do nvim --headless -l "$spec"; done
luac -p cadence.nvim/lua/cadence/*.lua cadence.nvim/plugin/*.lua
```

Manual smoke test: start/configure the daemon, register a project, then from
inside that directory run `nvim` and try `:CadOpen`, `:CadSpawn`, `:CadSwitch`,
`:CadUnion`, `:CadProposals`, `:CadDocSync`, and `:CadDocDiff`. A normal commit
advances the session pointer automatically.

## Related docs

- [DAEMON.md](../DAEMON.md) — install, token, environment, and project setup.
- [ARCHITECTURE.md](../ARCHITECTURE.md) — DAG, sync, and system design.
