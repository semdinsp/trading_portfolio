defmodule TradingPortfolioWeb.PageHTML do
  @moduledoc """
  This module contains pages rendered by PageController.

  See the `page_html` directory for all templates available.
  """
  use TradingPortfolioWeb, :html

  embed_templates "page_html/*"

  @doc "A rule's value as it reads on the page."
  def rule_value(v) when is_list(v), do: Enum.map_join(v, ", ", &to_string/1)

  def rule_value(%Date{} = d), do: Date.to_iso8601(d)

  def rule_value(%{} = v),
    do: Enum.map_join(Enum.sort(v), ", ", fn {k, d} -> "#{k}: #{rule_value(d)}" end)

  def rule_value(v) when is_atom(v), do: v |> to_string() |> String.replace("_", " ")
  def rule_value(v), do: to_string(v)

  @doc "An action as it reads on the page."
  def action_label(nil), do: "—"
  def action_label(a), do: a |> to_string() |> String.replace("_", " ")
end
