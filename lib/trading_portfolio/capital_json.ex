defmodule TradingPortfolio.CapitalJSON do
  @moduledoc """
  The capital view as JSON-ready maps, shared by the MCP tool and the
  `portfolio.capital` task. Every strategy carries its full `version_id`
  and source app; E(R) stays in its own app's units; dollars are USD per
  session, simulated from past results and never annualised.
  """

  def render(%{} = v) do
    %{
      label: v.label,
      capital: v.capital,
      levels:
        if(v.levels == :exploratory, do: "strong + leaning (exploratory)", else: "strong only"),
      regime: v.regime,
      rules_version: v.rules_version,
      live_fills: v.live_fills,
      set:
        for {p, s, e} <- v.chosen do
          strategy(p)
          |> Map.merge(%{
            size: s.units,
            fills_untested: s.fills_untested,
            capital_used: r2(e.peak_capital),
            open_risk: r2(s.risk),
            cost_round_trip: r2(e.cost_round_trip),
            blended_mean_r: r4(p.blended_r),
            lower_r: r4(p.lcb_r),
            expected_usd_per_session: r2(e.expected),
            lower_usd_per_session: r2(e.lower)
          })
        end,
      totals: Map.new(v.totals, fn {k, x} -> {k, r2(x)} end),
      did_not_fit:
        Enum.map(v.no_fit, fn n ->
          strategy(n.profile)
          |> Map.merge(%{
            reason: "one unit breaks #{limit(n.limit)}",
            needs_capital: n.min_capital
          })
        end) ++
          Enum.map(v.skipped, fn s -> strategy(s.profile) |> Map.put(:reason, s.reason) end),
      cannot_size:
        Enum.map(v.unavailable, fn p -> strategy(p) |> Map.put(:reason, p.unavailable) end)
    }
  end

  def compare(c) do
    %{
      added: c.added,
      dropped: c.dropped,
      grown: c.grown
    }
  end

  defp strategy(p) do
    %{
      app: p.app,
      version_id: p.version_id,
      name: p.name,
      # trading_live :live (real money) or :simulated; nil for paper apps.
      mode: p.mode,
      level: p.level,
      r_unit: p.r_unit,
      bet: p.family && "#{p.family} #{p.side}"
    }
  end

  defp limit({:bucket_open_risk, b}), do: "the #{b} bucket open-risk cap"
  defp limit({:bucket_gross_notional, b}), do: "the #{b} bucket notional cap"
  defp limit(name), do: name |> to_string() |> String.replace("_", " ")

  defp r2(x) when is_float(x), do: Float.round(x, 2)
  defp r2(xs) when is_list(xs), do: Enum.map(xs, &r2/1)
  defp r2(x), do: x
  defp r4(x) when is_float(x), do: Float.round(x, 4)
  defp r4(x), do: x
end
