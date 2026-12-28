# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :trading_portfolio,
  ecto_repos: [TradingPortfolio.Repo],
  generators: [timestamp_type: :utc_datetime, binary_id: true]

# Shared /status and /status/metrics (the app_status library).
config :app_status,
  app_name: :trading_portfolio,
  endpoint: TradingPortfolioWeb.Endpoint,
  extension: TradingPortfolio.StatusExtension

# trading_hub's node, joined after boot by TradingPortfolio.HubLink. Same
# machine (m6-mini) and the shared ~/.erlang.cookie. HUB_NODE overrides it
# (runtime.exs), like trading_risk's :hub_node.
config :trading_portfolio, :hub_node, :"trading_hub@m6-mini.local"

# Phone alerts (TradingPortfolio.Alerts) through :notifier, delivered by this
# app's Oban (notifications queue). Credentials are read in runtime.exs.
config :notifier, mode: :oban
config :trading_portfolio, :alerts_enabled, true

# Configure the endpoint
config :trading_portfolio, TradingPortfolioWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: TradingPortfolioWeb.ErrorHTML, json: TradingPortfolioWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: TradingPortfolio.PubSub,
  live_view: [signing_salt: "2giMfJML"]

# Configure LiveView
config :phoenix_live_view,
  # the attribute set on all root tags. Used for Phoenix.LiveView.ColocatedCSS.
  root_tag_attribute: "phx-r"

# Configure the mailer
#
# By default it uses the "Local" adapter which stores the emails
# locally. You can see the emails in your browser, at "/dev/mailbox".
#
# For production it's recommended to configure a different adapter
# at the `config/runtime.exs`.
config :trading_portfolio, TradingPortfolio.Mailer, adapter: Swoosh.Adapters.Local

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  trading_portfolio: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.3.0",
  trading_portfolio: [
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

config :elixir, :time_zone_database, Tzdata.TimeZoneDatabase

# The daily schedule (TradingPortfolio.Schedule), America/New_York. Cron
# runs weekdays; each step also skips NYSE holidays itself. Only reads
# other apps; writes only this app's own snapshots and regime checks.
config :trading_portfolio, Oban,
  repo: TradingPortfolio.Repo,
  # notifications: the :notifier library's delivery jobs (TradingPortfolio.Alerts).
  queues: [schedule: 1, notifications: 2],
  plugins: [
    # Keep a week of job history, to see whether the morning runs happened.
    {Oban.Plugins.Pruner, max_age: 8 * 24 * 60 * 60},
    {Oban.Plugins.Cron,
     timezone: "America/New_York",
     crontab: [
       {"45 8 * * 1-5", TradingPortfolio.Workers.PreOpen},
       # Every minute 09:31-09:45: confirm or switch once trading_signal
       # has evaluated today's label; unconfirmed at 09:45.
       {"31-45 9 * * 1-5", TradingPortfolio.Workers.Confirm},
       # Every 15 minutes while the market is open (Schedule.intraday/1
       # skips the runs outside 09:45 to the close).
       {"*/15 9-16 * * 1-5", TradingPortfolio.Workers.Intraday},
       # After the close (16:00, or 13:00 on early-close days).
       {"15 16 * * 1-5", TradingPortfolio.Workers.PostClose}
     ]}
  ]

# Source apps (read only). Ports per trading_hub's :cluster_app_ports and
# each app's own config; runtime.exs overrides from env vars.
config :trading_portfolio, :sources,
  trading_system: [api_url: "http://localhost:4005", mcp_url: "http://localhost:4004/mcp"],
  trading_options_sim: [api_url: "http://localhost:4013", mcp_url: "http://localhost:4013/mcp"],
  trading_pairs: [api_url: "http://localhost:4009", mcp_url: "http://localhost:4009/mcp"],
  trading_live: [mcp_url: "http://localhost:4007/mcp"],
  trading_signal: [mcp_url: "http://localhost:4006/mcp"],
  trading_risk: [mcp_url: "http://localhost:4001/mcp"]

# Capital view defaults (editable on the page in phase 3; never written to
# trading_live). "now" is only the fallback when trading_risk can't give a
# USD net liquidation.
config :trading_portfolio, :capital,
  now: 12_000,
  target: 100_000,
  presets: [12_000, 25_000, 50_000, 100_000, 250_000]

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
