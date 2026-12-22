defmodule TradingPortfolio.Sources.McpClient do
  @moduledoc """
  Calls one **read** tool on a sibling app's MCP server. Generalised from
  `trading_signal`'s `SignalUsage.McpClient` (Anubis streamable HTTP,
  `Accept: application/json` so replies are plain JSON; handshake
  `initialize` → `notifications/initialized` → `tools/call`).

  Every call is checked against `TradingPortfolio.Sources.ReadOnly` first;
  a tool not on the allowlist returns `{:error, :not_allowed}` without any
  request being built.

  A down or tunnelled-but-dropped source returns `{:error, "unreachable: ..."}`;
  callers treat that as "source down", never as empty data.

  Tests stub the transport with `Req.Test` via
  `config :trading_portfolio, :sources_req_options`.
  """

  alias TradingPortfolio.Sources
  alias TradingPortfolio.Sources.ReadOnly

  @protocol_version "2025-03-26"

  @spec call(atom(), String.t(), map()) :: {:ok, term()} | {:error, term()}
  def call(app, tool, args \\ %{}) do
    # Refuse before the handshake: a non-allowlisted call sends nothing.
    if ReadOnly.mcp_allowed?(app, tool),
      do: with_session(app, fn call -> call.(tool, args) end),
      else: {:error, :not_allowed}
  end

  @doc """
  Open one MCP session on `app` and pass `fun` a `call.(tool, args)`
  function that reuses it (one handshake for many calls, e.g. a strategy's
  trade pages). Every call is still checked against the allowlist.
  """
  @spec with_session(atom(), ((String.t(), map() -> {:ok, term()} | {:error, term()}) -> result)) ::
          result | {:error, term()}
        when result: term()
  def with_session(app, fun) do
    cfg = Sources.config(app)

    if cfg[:mcp_token] in [nil, ""] do
      {:error, "no MCP token configured for #{app}"}
    else
      base =
        Req.new(
          url: cfg[:mcp_url],
          method: :post,
          headers: [
            {"authorization", "Bearer " <> cfg[:mcp_token]},
            {"accept", "application/json"}
          ],
          receive_timeout: Sources.timeout(),
          retry: false,
          redirect: false
        )
        |> Req.merge(Application.get_env(:trading_portfolio, :sources_req_options, []))

      with {:ok, session} <- initialize(base),
           req = with_session_header(base, session),
           {:ok, _} <- post(req, %{jsonrpc: "2.0", method: "notifications/initialized"}) do
        fun.(fn tool, args -> call_tool(req, app, tool, args) end)
      end
    end
  end

  defp call_tool(req, app, tool, args) do
    if ReadOnly.mcp_allowed?(app, tool) do
      with {:ok, resp} <-
             post(req, %{
               jsonrpc: "2.0",
               id: 2,
               method: "tools/call",
               params: %{name: tool, arguments: args}
             }),
           {:ok, body} <- decode_json(resp.body) do
        decode_result(body)
      end
    else
      {:error, :not_allowed}
    end
  end

  defp initialize(req) do
    params = %{
      protocolVersion: @protocol_version,
      capabilities: %{},
      clientInfo: %{name: "trading_portfolio", version: "1"}
    }

    with {:ok, resp} <- post(req, %{jsonrpc: "2.0", id: 1, method: "initialize", params: params}) do
      {:ok, List.first(Req.Response.get_header(resp, "mcp-session-id"))}
    end
  end

  defp with_session_header(req, nil), do: req

  defp with_session_header(req, session),
    do: Req.Request.put_header(req, "mcp-session-id", session)

  defp post(req, body) do
    case Req.request(req, json: body) do
      {:ok, %Req.Response{status: status} = resp} when status in 200..299 -> {:ok, resp}
      {:ok, %Req.Response{status: 401}} -> {:error, "unauthorized (401): check the token"}
      {:ok, %Req.Response{status: status}} -> {:error, "HTTP #{status}"}
      {:error, exception} -> {:error, "unreachable: #{Exception.message(exception)}"}
    end
  end

  defp decode_json(body) when is_map(body), do: {:ok, body}

  defp decode_json(body) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, decoded} -> {:ok, decoded}
      {:error, _} -> {:error, "response is not JSON"}
    end
  end

  defp decode_json(_), do: {:error, "response is not JSON"}

  defp decode_result(%{"result" => %{"isError" => true} = result}),
    do: {:error, "tool error: #{first_text(result) || "no message"}"}

  defp decode_result(%{"result" => result}) do
    case first_text(result) do
      nil -> {:error, "tool result has no text content"}
      text -> decode_json(text)
    end
  end

  defp decode_result(%{"error" => %{"message" => message}}), do: {:error, "MCP error: #{message}"}
  defp decode_result(_), do: {:error, "unexpected MCP response"}

  defp first_text(%{"content" => [%{"text" => text} | _]}) when is_binary(text), do: text
  defp first_text(_), do: nil
end
