defmodule TradingPortfolio.Sources.ReadOnly do
  @moduledoc """
  The only calls this app may make to another app. Advisory only: it
  never places an order, promotes, activates or resizes anything.

  The sibling servers can't be relied on to enforce this: in trading_live
  and trading_signal, read tools declare no scope and an `mcp:read` token
  is still accepted by the transport for write tools' discovery. So the
  allowlist lives here, on the client, and `McpClient`/`RestClient`
  refuse anything not on it **before** any request is built.

  Tokens configured for this app must carry read scopes only
  (`mcp:read`; `strategies:read` for trading_system and trading_options_sim,
  `api:read` for trading_pairs); see `config/runtime.exs`.

  `TradingPortfolio.Sources.ReadOnlyTest` fails if a tool name here looks
  like a write, or if any client can issue a non-allowlisted call.
  """

  @mcp_tools %{
    trading_live:
      ~w(list_strategies list_trades get_expectancy_by_regime_all get_allocation_state),
    trading_signal: ~w(get_current_regime list_regime_transitions list_regime_sessions),
    trading_risk: ~w(get_pnl_now get_account_equity get_net_liquidation_history),
    trading_system: ~w(),
    trading_options_sim: ~w(),
    trading_pairs: ~w()
  }

  # REST is GET-only; paths are patterns with :id segments.
  @rest_paths %{
    trading_system: ~w(/api/v1/versions/metrics /api/v1/versions/:id/regime_edge),
    trading_options_sim: ~w(/api/v1/versions /api/v1/versions/:id/regime_edge),
    trading_pairs: ~w(/api/v1/strategies /api/v1/versions/:id/regime_edge)
  }

  # Verbs that name a mutation. A tool on the allowlist must contain none.
  @write_words ~w(create update delete set activate deactivate promote downgrade kill
                  recover start stop queue close retry adjust rescale pin note amend
                  snapshot propose place cancel submit resize write put post fork
                  duplicate merge add remove enroll unenroll toggle link unlink unpromote
                  retire reactivate pause rate mark import conclude abort enforce)

  def mcp_tools, do: @mcp_tools
  def rest_paths, do: @rest_paths
  def write_words, do: @write_words

  @doc "Whether `tool` may be called on `app`."
  @spec mcp_allowed?(atom(), String.t()) :: boolean()
  def mcp_allowed?(app, tool), do: tool in Map.get(@mcp_tools, app, [])

  @doc "Whether a GET of `path` (no query string) may be made to `app`."
  @spec rest_allowed?(atom(), String.t()) :: boolean()
  def rest_allowed?(app, path) do
    segments = String.split(path, "/", trim: true)

    app
    |> then(&Map.get(@rest_paths, &1, []))
    |> Enum.any?(fn pattern -> match_path?(String.split(pattern, "/", trim: true), segments) end)
  end

  defp match_path?([], []), do: true
  # An :id segment is an identifier only (UUIDs, integer ids, slugs), so a
  # source-supplied id cannot add "..", "?" or "#" to the requested URL.
  defp match_path?([":" <> _ | p], [id | s]),
    do: Regex.match?(~r/\A[A-Za-z0-9_-]+\z/, id) and match_path?(p, s)

  defp match_path?([x | p], [x | s]), do: match_path?(p, s)
  defp match_path?(_, _), do: false

  @doc "True when a tool name contains a mutation verb as one of its words."
  def write_like?(name) do
    name |> String.split("_") |> Enum.any?(&(&1 in @write_words))
  end
end
