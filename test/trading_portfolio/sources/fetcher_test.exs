defmodule TradingPortfolio.Sources.FetcherTest do
  use ExUnit.Case, async: true

  alias TradingPortfolio.Sources.Fetcher

  test "a malformed body marks that one source down instead of crashing the fetch" do
    Req.Test.stub(TradingPortfolio.Sources, fn conn -> Plug.Conn.send_resp(conn, 200, "oops") end)

    assert {:error, _reason} = Fetcher.fetch(:trading_system)
  end

  test "versions are paged to total_count, past the server's 100-row clamp" do
    total = 150

    Req.Test.stub(TradingPortfolio.Sources, fn conn ->
      conn = Plug.Conn.fetch_query_params(conn)

      case conn.request_path do
        "/api/v1/versions" ->
          offset = String.to_integer(conn.query_params["offset"] || "0")
          stage = conn.query_params["stage"]
          ids = offset..min(offset + 99, total - 1)//1

          Req.Test.json(conn, %{
            "strategy_versions" =>
              for(i <- ids, do: %{"id" => "#{stage}-#{i}", "lifecycle_stage" => stage}),
            "total_count" => total
          })

        _ ->
          Plug.Conn.send_resp(conn, 404, "")
      end
    end)

    assert {:ok, %{records: records}} = Fetcher.fetch(:trading_options_sim)
    assert length(records) == 2 * total
  end

  test "a list without total_count fails the source rather than truncating" do
    Req.Test.stub(TradingPortfolio.Sources, fn conn ->
      Req.Test.json(conn, %{"strategy_versions" => []})
    end)

    assert {:error, msg} = Fetcher.fetch(:trading_options_sim)
    assert msg =~ "total_count"
  end

  describe "trading_risk net liquidation" do
    @pnl ~s({"active_account_id":"U1","active_balances":{"NetLiquidation":{"value":"12058.59","currency":"CAD"}}})
    @equity ~s({"account_id":"U1","base_currency":"CAD","net_liquidation":"12058.59","as_of":"2026-12-23T04:39:50Z","fx_to_usd":{"CAD":"0.69702","USD":"1"},"fx_as_of":"2026-12-23T04:40:39Z"})

    defp stub_risk(equity_reply) do
      test_pid = self()

      Req.Test.stub(TradingPortfolio.Sources, fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        msg = Jason.decode!(body)

        case msg["method"] do
          "initialize" ->
            Req.Test.json(conn, %{"jsonrpc" => "2.0", "id" => 1, "result" => %{}})

          "tools/call" ->
            name = get_in(msg, ["params", "name"])
            send(test_pid, {:tool, name, get_in(msg, ["params", "arguments"])})

            text =
              case name do
                "get_pnl_now" -> {:text, @pnl}
                "get_account_equity" -> equity_reply
              end

            case text do
              {:text, t} ->
                Req.Test.json(conn, %{
                  "jsonrpc" => "2.0",
                  "id" => 2,
                  "result" => %{"content" => [%{"type" => "text", "text" => t}]}
                })

              :fail ->
                Plug.Conn.send_resp(conn, 500, "")
            end

          _ ->
            Plug.Conn.send_resp(conn, 202, "")
        end
      end)
    end

    test "adds get_account_equity's USD rate for the account get_pnl_now names" do
      stub_risk({:text, @equity})

      assert {:ok, %{value: 12058.59, currency: "CAD", usd_rate: 0.69702, account_id: "U1"}} =
               Fetcher.fetch(:trading_risk)

      assert_received {:tool, "get_account_equity", %{"account_id" => "U1"}}
    end

    test "if get_account_equity fails, get_pnl_now's figure stands without a rate" do
      stub_risk(:fail)

      assert {:ok, nl} = Fetcher.fetch(:trading_risk)
      assert nl.value == 12058.59
      refute Map.has_key?(nl, :usd_rate)
    end
  end
end
