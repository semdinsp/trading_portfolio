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
      # Start a worker by calling: TradingPortfolio.Worker.start_link(arg)
      # {TradingPortfolio.Worker, arg},
      # Start to serve requests, typically the last entry
      TradingPortfolioWeb.Endpoint
    ]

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
