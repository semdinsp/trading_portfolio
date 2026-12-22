import Config

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :trading_portfolio, TradingPortfolio.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  database: "trading_portfolio_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :trading_portfolio, TradingPortfolioWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "Nx84bIDaN5UEtcsd/fAak96OOv8sRY5QqSQvR37KzGqM4S8O8G1A3I/5gWpdfVpz",
  server: false

# In test we don't send emails
config :trading_portfolio, TradingPortfolio.Mailer, adapter: Swoosh.Adapters.Test

# Disable swoosh api client as it is only required for production adapters
config :swoosh, :api_client, false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true

# Run the real /mcp transport in tests (Plug.Test has no listening socket,
# so Anubis would otherwise leave it off).
config :trading_portfolio, :mcp_force_start, true

# Source clients go through Req.Test stubs in tests; nothing reaches a
# real sibling app.
config :trading_portfolio, :sources_req_options, plug: {Req.Test, TradingPortfolio.Sources}

config :trading_portfolio, :sources,
  trading_system: [api_url: "http://system.test", api_token: "t"],
  trading_options_sim: [api_url: "http://options.test", api_token: "t"],
  trading_pairs: [api_url: "http://pairs.test", api_token: "t"],
  trading_live: [mcp_url: "http://live.test/mcp", mcp_token: "t"],
  trading_signal: [mcp_url: "http://signal.test/mcp", mcp_token: "t"],
  trading_risk: [mcp_url: "http://risk.test/mcp", mcp_token: "t"]

# Tests aren't distributed: never try to join a hub.
config :trading_portfolio, :hub_node, :trading_hub@localhost
config :trading_portfolio, :hub_link, false

# Never send phone alerts from the test suite.
config :trading_portfolio, :alerts_enabled, false

# No queues or cron in tests; jobs are run by hand with Oban.Testing.
config :trading_portfolio, Oban, testing: :manual
