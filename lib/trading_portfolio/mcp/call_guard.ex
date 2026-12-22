defmodule TradingPortfolio.MCP.CallGuard do
  @moduledoc """
  Guardrails for MCP tool calls, same as `trading_live`'s `MCP.CallGuard`.
  Anubis runs `execute/2` synchronously in the client's session process
  with no middleware hook, so each tool wraps its body here:

    * `run/2` — a time budget (`Task.async` + `yield`), so a slow query
      can't hang an agent session;
    * `rate_limited?/2` — every tool call is capped per token per minute.

  This process only owns the public ETS table for the rate-limit
  counters, so the table outlives any session process.
  """
  use GenServer

  require Logger

  @table __MODULE__
  @timeout_ms 10_000
  @rate_limit_window_ms 60_000
  @rate_limit_max_calls 30

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @spec run((-> result), pos_integer()) :: result | {:error, :timeout} when result: term()
  def run(fun, timeout_ms \\ @timeout_ms) when is_function(fun, 0) do
    task = Task.async(fun)

    case Task.yield(task, timeout_ms) || Task.shutdown(task, :brutal_kill) do
      {:ok, result} ->
        result

      nil ->
        Logger.warning("MCP CallGuard: tool call exceeded #{timeout_ms}ms, aborted")
        {:error, :timeout}
    end
  end

  @doc "Count a call by `identity` to `tool`; true once over the per-minute cap."
  def rate_limited?(identity, tool) do
    window = div(System.system_time(:millisecond), @rate_limit_window_ms)
    key = {identity, tool, window}
    :ets.update_counter(@table, key, {2, 1}, {key, 0}) > @rate_limit_max_calls
  end

  @impl true
  def init(_opts) do
    :ets.new(@table, [:named_table, :public, :set, write_concurrency: true])
    {:ok, %{}}
  end
end
