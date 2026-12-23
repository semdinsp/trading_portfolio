defmodule TradingPortfolioWeb.MCPIntegrationTest do
  @moduledoc """
  The real `/mcp` transport end to end: auth, session handshake and tool
  calls (same shape as trading_pairs' MCP integration test).
  """
  use TradingPortfolioWeb.ConnCase, async: false

  alias TradingPortfolio.ApiTokens

  defp token do
    {:ok, raw, _} = ApiTokens.create(%{label: "mcp-test", scopes: ["mcp:read"]})
    raw
  end

  defp mcp(raw, body, session \\ nil) do
    build_conn()
    |> put_req_header("authorization", "Bearer #{raw}")
    |> put_req_header("accept", "application/json, text/event-stream")
    |> then(&if(session, do: put_req_header(&1, "mcp-session-id", session), else: &1))
    |> post("/mcp", body)
  end

  defp open_session(raw) do
    conn =
      mcp(raw, %{
        "jsonrpc" => "2.0",
        "id" => 1,
        "method" => "initialize",
        "params" => %{
          "protocolVersion" => "2025-03-26",
          "capabilities" => %{},
          "clientInfo" => %{"name" => "test", "version" => "1.0"}
        }
      })

    assert conn.status == 200
    List.first(get_resp_header(conn, "mcp-session-id"))
  end

  defp call(raw, session, name, args \\ %{}) do
    mcp(
      raw,
      %{
        "jsonrpc" => "2.0",
        "id" => 2,
        "method" => "tools/call",
        "params" => %{"name" => name, "arguments" => args}
      },
      session
    ).resp_body
  end

  test "an unauthenticated request is rejected with 401", %{conn: conn} do
    conn =
      conn
      |> put_req_header("accept", "application/json, text/event-stream")
      |> post("/mcp", %{"jsonrpc" => "2.0", "id" => 1, "method" => "tools/list"})

    assert conn.status == 401
  end

  test "a read token lists exactly the read tools and can call them" do
    raw = token()
    session = open_session(raw)

    tools =
      mcp(raw, %{"jsonrpc" => "2.0", "id" => 9, "method" => "tools/list"}, session).resp_body

    for t <- ~w(get_rules get_source_health get_plan get_capital_plan get_track_record),
        do: assert(tools =~ t)

    assert call(raw, session, "get_rules") =~ "2026-12-21.3"
    assert call(raw, session, "get_source_health") =~ "no snapshot yet"
  end

  test "a wrong or revoked token is rejected with 401" do
    {:ok, raw, tok} = ApiTokens.create(%{label: "mcp-test", scopes: ["mcp:read"]})
    list = %{"jsonrpc" => "2.0", "id" => 1, "method" => "tools/list"}

    assert mcp("not-a-token", list).status == 401
    {:ok, _} = ApiTokens.revoke(tok)
    assert mcp(raw, list).status == 401
  end

  test "a token without mcp:read cannot call a tool" do
    {:ok, raw, _} = ApiTokens.create(%{label: "api-only", scopes: ["api:read"]})
    session = open_session(raw)
    body = call(raw, session, "get_rules")
    refute body =~ "2026-12-21"
    assert body =~ "insufficient_scope"
  end

  test "a tool that does not exist cannot be called" do
    raw = token()
    session = open_session(raw)
    body = call(raw, session, "activate_strategy", %{"strategy_id" => "x"})
    refute body =~ ~s("isError":false)
    assert body =~ "error" or body =~ "isError"
  end

  test "get_plan builds from the latest stored snapshot" do
    sources = %{
      trading_system: {:ok, %{records: []}},
      trading_options_sim: {:error, "unreachable: econnrefused"},
      trading_pairs: {:ok, %{records: []}},
      trading_live: {:ok, %{records: [], limits: %{}}},
      trading_signal:
        {:ok, %{label: "normal|up", session_date: ~D[2026-12-21], evaluated_at: nil}},
      trading_risk: {:error, "no NetLiquidation for an active account"}
    }

    {:ok, _} = TradingPortfolio.Snapshots.record(sources, "manual")

    raw = token()
    session = open_session(raw)
    body = call(raw, session, "get_plan")

    assert body =~ "normal|up"
    assert body =~ "simulated from past results"
    assert body =~ "trading_options_sim"
  end

  test "get_capital_plan builds Now, Target and presets from the latest snapshot" do
    limits = %{
      account_equity: 12_000.0,
      risk_per_trade: 0.003,
      max_open_risk: 0.02,
      max_gross_notional: 1.0,
      buckets: [],
      strategy_exposures: %{}
    }

    sources = %{
      trading_system: {:ok, %{records: []}},
      trading_options_sim: {:ok, %{records: []}},
      trading_pairs: {:ok, %{records: []}},
      trading_live: {:ok, %{records: [], limits: limits}},
      trading_signal:
        {:ok, %{label: "normal|up", session_date: ~D[2026-12-21], evaluated_at: nil}},
      trading_risk: {:ok, %{value: 12_000.0, currency: "USD", account_id: "U1"}}
    }

    {:ok, _} = TradingPortfolio.Snapshots.record(sources, "manual")

    raw = token()
    body = call(raw, open_session(raw), "get_capital_plan")

    assert body =~ "presets"
    assert body =~ "now_to_target"
    assert body =~ "simulated from past results"
  end

  test "get_track_record reports the verdict, unproven with nothing measured" do
    raw = token()
    body = call(raw, open_session(raw), "get_track_record")

    assert body =~ "unproven"
    assert body =~ "0 of 20 sessions"
    assert body =~ "same dollars at risk"
  end
end
