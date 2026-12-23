defmodule TradingPortfolio.MCPStub do
  @moduledoc """
  A `Req.Test` stub for a sibling app's MCP server. `reply` gets
  `(tool_name, arguments)` and returns what that `tools/call` answers:

    * `{:json, map}` — a text content block holding `map` as JSON
    * `{:text, string}` — a text content block holding `string`
    * `{:result, map}` — the JSON-RPC `result` as given
    * `{:rpc_error, message}` — a JSON-RPC `error`
    * `{:status, code}` — that HTTP status, no body

  The handshake (`initialize`, `notifications/initialized`) always succeeds
  unless `init: {:status, code}` is given.
  """

  def stub(reply, opts \\ []) do
    init = Keyword.get(opts, :init, :ok)

    Req.Test.stub(TradingPortfolio.Sources, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      msg = Jason.decode!(body)

      case {msg["method"], init} do
        {"initialize", {:status, code}} ->
          Plug.Conn.send_resp(conn, code, "")

        {"initialize", _} ->
          conn
          |> Plug.Conn.put_resp_header("mcp-session-id", "s1")
          |> Req.Test.json(%{"jsonrpc" => "2.0", "id" => 1, "result" => %{}})

        {"tools/call", _} ->
          params = msg["params"]
          respond(conn, reply.(params["name"], params["arguments"] || %{}))

        _ ->
          Plug.Conn.send_resp(conn, 202, "")
      end
    end)
  end

  defp respond(conn, {:json, data}), do: respond(conn, {:text, Jason.encode!(data)})

  defp respond(conn, {:text, text}),
    do: respond(conn, {:result, %{"content" => [%{"type" => "text", "text" => text}]}})

  defp respond(conn, {:result, result}),
    do: Req.Test.json(conn, %{"jsonrpc" => "2.0", "id" => 2, "result" => result})

  defp respond(conn, {:rpc_error, message}),
    do:
      Req.Test.json(conn, %{
        "jsonrpc" => "2.0",
        "id" => 2,
        "error" => %{"code" => -32_000, "message" => message}
      })

  defp respond(conn, {:status, code}), do: Plug.Conn.send_resp(conn, code, "")
end
