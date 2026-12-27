defmodule TradingPortfolioWeb.Router do
  use TradingPortfolioWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {TradingPortfolioWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  scope "/", TradingPortfolioWeb do
    pipe_through :browser

    live "/", PortfolioLive
    live "/performance", PerformanceLive
    get "/rules", PageController, :home
    live "/settings", SettingsLive
  end

  # Unauthenticated on purpose, like every sibling: AppStatus.Plug serves
  # /status and /status/metrics for trading_hub's cluster page.
  forward "/status", AppStatus.Plug

  # MCP: auth lives in the server (TokenValidator + per-tool mcp:read).
  # Every tool is a read; see TradingPortfolio.ReadOnlyTest.
  forward "/mcp", Anubis.Server.Transport.StreamableHTTP.Plug, server: TradingPortfolio.MCP.Server

  # Enable LiveDashboard and Swoosh mailbox preview in development
  if Application.compile_env(:trading_portfolio, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: TradingPortfolioWeb.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end
end
