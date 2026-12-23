defmodule TradingPortfolio.Sources.McpClientTest do
  @moduledoc """
  Every way a sibling's MCP server can fail comes back as `{:error, _}`,
  which the fetcher turns into "source down", never into empty data.
  """
  use ExUnit.Case, async: true

  alias TradingPortfolio.MCPStub
  alias TradingPortfolio.Sources.McpClient

  defp call(reply, opts \\ []) do
    MCPStub.stub(reply, opts)
    McpClient.call(:trading_signal, "get_current_regime")
  end

  test "a text result is decoded as JSON" do
    assert {:ok, %{"label" => "normal|up"}} =
             call(fn _, _ -> {:json, %{"label" => "normal|up"}} end)
  end

  test "a tool that isn't on the allowlist sends nothing" do
    Req.Test.stub(TradingPortfolio.Sources, fn _ -> flunk("a request was sent") end)
    assert {:error, :not_allowed} = McpClient.call(:trading_live, "activate_strategy")
  end

  test "a refused token is reported as unauthorized" do
    assert {:error, "unauthorized (401)" <> _} =
             call(fn _, _ -> :unused end, init: {:status, 401})
  end

  test "an HTTP error on the tool call is an error" do
    assert {:error, "HTTP 500"} = call(fn _, _ -> {:status, 500} end)
  end

  test "an unreachable server is an error" do
    Req.Test.stub(TradingPortfolio.Sources, &Req.Test.transport_error(&1, :econnrefused))
    assert {:error, "unreachable: " <> _} = McpClient.call(:trading_signal, "get_current_regime")
  end

  test "a tool error is an error, with its message" do
    result = %{"isError" => true, "content" => [%{"type" => "text", "text" => "boom"}]}
    assert {:error, "tool error: boom"} = call(fn _, _ -> {:result, result} end)
  end

  test "a JSON-RPC error is an error" do
    assert {:error, "MCP error: no such tool"} = call(fn _, _ -> {:rpc_error, "no such tool"} end)
  end

  test "text that isn't JSON is an error" do
    assert {:error, "response is not JSON"} = call(fn _, _ -> {:text, "hello"} end)
  end

  test "a result with no text content is an error" do
    assert {:error, "tool result has no text content"} =
             call(fn _, _ -> {:result, %{"content" => []}} end)
  end
end
