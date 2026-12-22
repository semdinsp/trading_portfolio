defmodule TradingPortfolioWeb.PageController do
  use TradingPortfolioWeb, :controller

  def home(conn, _params) do
    render(conn, :home)
  end
end
