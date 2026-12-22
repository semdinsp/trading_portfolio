defmodule TradingPortfolio.MCP.Tool do
  @moduledoc """
  Shared reply handling for the MCP tools (same as trading_pairs'): every
  tool body runs under `CallGuard.run/1` and returns `{:ok, body}` or
  `{:error, message}`, turned into an Anubis reply here. Every tool is a
  read; the per-token rate limit applies to all of them.
  """

  alias Anubis.MCP.Error
  alias Anubis.Server.{Frame, Response}
  alias TradingPortfolio.MCP.CallGuard

  def reply(frame, name, fun) do
    identity = Frame.subject(frame) || "anonymous"

    if CallGuard.rate_limited?(identity, name) do
      {:error, Error.execution("rate limit exceeded for #{name}"), frame}
    else
      case CallGuard.run(fun) do
        {:ok, body} -> {:reply, Response.json(Response.tool(), body), frame}
        {:error, :timeout} -> {:error, Error.execution("#{name} timed out"), frame}
        {:error, message} -> {:error, Error.execution(to_string(message)), frame}
      end
    end
  end
end
