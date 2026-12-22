defmodule TradingPortfolio.StatusExtension do
  @moduledoc """
  `AppStatus.Extension` for /status: whether this node is distributed and
  connected to trading_hub, like trading_risk's `hub_connected`.
  """
  @behaviour AppStatus.Extension

  @impl true
  def extra_metrics, do: TradingPortfolio.HubLink.status()
end
