defmodule TradingPortfolio.Repo do
  use Ecto.Repo,
    otp_app: :trading_portfolio,
    adapter: Ecto.Adapters.Postgres
end
