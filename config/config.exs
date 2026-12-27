# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :sense,
  ecto_repos: [Sense.Repo]

# Existing databases record their migrations here, not in Ecto's default table.
config :sense, Sense.Repo,
  migration_source: "ecto_schema_migrations",
  types: Sense.PostgresTypes

config :sense, Oban,
  repo: Sense.Repo,
  queues: [sync: 1, email: 1],
  plugins: [
    {Oban.Plugins.Pruner, max_age: 7 * 24 * 60 * 60},
    {Oban.Plugins.Lifeline, rescue_after: :timer.minutes(20)}
  ]

config :sense, :plaid, url: "https://production.plaid.com"
config :sense, :market_prices, []

config :sense, Sense.Mailer, adapter: Swoosh.Adapters.Local
# Only needed by adapters that send over HTTP.
config :swoosh, api_client: false

# Configure the endpoint
config :sense, SenseWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: SenseWeb.ErrorHTML, json: SenseWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Sense.PubSub,
  live_view: [signing_salt: "duIKWGxX"]

# Configure LiveView
config :phoenix_live_view,
  # the attribute set on all root tags. Used for Phoenix.LiveView.ColocatedCSS.
  root_tag_attribute: "phx-r"

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  sense: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.3.3",
  sense: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

config :phoenix, :filter_parameters, ["password", "secret", "client_id", "token"]

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
