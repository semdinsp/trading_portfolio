defmodule TradingPortfolioWeb.PortfolioLive.LimitsForm do
  @moduledoc """
  Parsing the page's capital and limit what-if inputs. Anything malformed
  reads as blank (nil), never as an error.
  """

  def positive(s) when not is_binary(s), do: nil

  def positive(s) when is_binary(s) do
    case Float.parse(String.replace(s, ~r/[,$\s]/, "")) do
      {v, _} when v > 0 -> v
      _ -> nil
    end
  end

  # Keep only string values in the shape the form renders, so an odd
  # payload can't break the page on the next render.
  def clean_limit_form(form) do
    top =
      for k <- ~w(risk_per_trade max_open_risk max_gross_notional),
          is_binary(form[k]),
          into: %{},
          do: {k, form[k]}

    buckets =
      for {name, b} <- (is_map(form["buckets"]) && form["buckets"]) || %{},
          is_binary(name) and is_map(b),
          into: %{} do
        {name,
         for(k <- ~w(max_open_risk max_gross_notional), is_binary(b[k]), into: %{}, do: {k, b[k]})}
      end

    Map.put(top, "buckets", buckets)
  end

  # Percent strings -> fractions; blank keeps trading_live's value.
  def parse_limits(form) do
    p = fn s -> with v when is_number(v) <- positive(s), do: v / 100.0 end

    %{
      risk_per_trade: p.(form["risk_per_trade"]),
      max_open_risk: p.(form["max_open_risk"]),
      max_gross_notional: p.(form["max_gross_notional"]),
      buckets:
        for {name, b} <- (is_map(form["buckets"]) && form["buckets"]) || %{},
            is_map(b),
            into: %{} do
          {name,
           %{
             max_open_risk: p.(b["max_open_risk"]),
             max_gross_notional: p.(b["max_gross_notional"])
           }}
        end
    }
  end
end
