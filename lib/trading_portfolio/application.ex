defmodule TradingPortfolio.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      TradingPortfolioWeb.Telemetry,
      TradingPortfolio.Repo,
      {DNSCluster, query: Application.get_env(:trading_portfolio, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: TradingPortfolio.PubSub},
      {Oban, Application.fetch_env!(:trading_portfolio, Oban)},
      TradingPortfolio.MCP.CallGuard,
      TradingPortfolio.Snapshots.Cache,
      # Binds no port: registers the transport the /mcp plug talks to,
      # riding on the Endpoint. Tests force it on (Plug.Test has no
      # listening socket), same as trading_pairs and trading_live.
      {TradingPortfolio.MCP.Server,
       transport:
         {:streamable_http, start: Application.get_env(:trading_portfolio, :mcp_force_start)}},
      TradingPortfolioWeb.Endpoint
    ]

    # Join trading_hub's cluster after boot; never blocks or crashes startup.
    children =
      if Application.get_env(:trading_portfolio, :hub_link, true),
        do: children ++ [TradingPortfolio.HubLink],
        else: children

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: TradingPortfolio.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    TradingPortfolioWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
