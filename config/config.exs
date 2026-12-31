import Config

config :cadence_daemon,
  ecto_repos: [Cadence.Daemon.Repo]

config :cadence_server,
  ecto_repos: [Cadence.Server.Repo],
  ash_domains: [Cadence.Server.Accounts]

config :cadence_server, Cadence.ServerWeb.Endpoint,
  adapter: Bandit.PhoenixAdapter,
  url: [host: "localhost"],
  pubsub_server: Cadence.Server.PubSub,
  render_errors: [
    formats: [html: Cadence.ServerWeb.ErrorHTML, json: Cadence.ServerWeb.ErrorJSON],
    layout: [html: {Cadence.ServerWeb.Layouts, :app}]
  ]

config :phoenix, :json_library, Jason

# Browser asset pipeline (spec §11): pinned Tailwind CLI and esbuild binaries
# fetched by the hex build tasks; no Node/npm toolchain is required.
config :tailwind,
  version: "4.3.0",
  cadence_server: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/css/app.css
    ),
    cd: Path.expand("../apps/cadence_server", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

config :esbuild,
  version: "0.25.4",
  cadence_server: [
    args:
      ~w(js/app.js js/theme.js js/passkeys.js --bundle --target=es2022 --outdir=../priv/static/js),
    cd: Path.expand("../apps/cadence_server/assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Markdown code-block highlighting uses MDEx's built-in Lumis engine; the
# lumis_wasm_* language packages in cadence_server supply the parsers.
config :mdex, parser: MDExNative
config :mdex_native, syntax_highlighter: :lumis

config :ash, default_string_length_count: :codepoints

import_config "#{config_env()}.exs"
