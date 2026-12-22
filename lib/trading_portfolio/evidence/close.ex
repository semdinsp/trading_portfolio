defmodule TradingPortfolio.Evidence.Close do
  @moduledoc """
  One closed trade, normalised from any source app. The only shape the
  evidence code accepts.

  Two fields are deliberately absent:

    * there is no closing-label regime field. `entry_regime` is the label
      in force when the trade was **entered**; a source that can only
      supply the day's closing label has no `Close` records built from it
      (see `TradingPortfolio.Sources.Normalize`). That is how "a
      closing-label regime never reaches an evidence calculation" is
      enforced: by the type, not by a filter someone could forget.
    * there is no cross-app R. `r` is in the source app's own units
      (`r_unit` says which), and evidence is only ever computed within
      one record (one app, one version).

  `r` and `pnl_net` are net of costs. `churn?` closes are dropped before
  any statistic.
  """

  @derive Jason.Encoder
  @enforce_keys [:app, :version_id, :session_date, :entry_regime, :r, :r_unit]
  defstruct [
    :app,
    :version_id,
    :source_version_id,
    :trade_id,
    :session_date,
    :entry_regime,
    :r,
    :r_unit,
    :pnl_net,
    :pnl_gross,
    :entered_at,
    :exited_at,
    :symbol,
    :side,
    :quantity,
    :multiplier,
    :entry_price,
    :risk_dollars,
    churn?: false,
    # trading_live only: a simulated (paper-mode) fill, not a broker fill.
    simulated?: false
  ]

  @type t :: %__MODULE__{
          app: atom(),
          version_id: String.t(),
          source_version_id: String.t() | nil,
          trade_id: term(),
          session_date: Date.t(),
          entry_regime: String.t(),
          r: float(),
          r_unit: :stop_distance | :premium_at_risk | :stop_pct_of_gross,
          pnl_net: float() | nil,
          pnl_gross: float() | nil,
          entered_at: DateTime.t() | nil,
          exited_at: DateTime.t() | nil,
          symbol: String.t() | nil,
          side: atom() | nil,
          quantity: number() | nil,
          multiplier: number() | nil,
          simulated?: boolean(),
          entry_price: float() | nil,
          risk_dollars: float() | nil,
          churn?: boolean()
        }
end
