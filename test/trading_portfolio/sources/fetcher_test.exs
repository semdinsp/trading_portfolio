defmodule TradingPortfolio.Sources.FetcherTest do
  use ExUnit.Case, async: true

  alias TradingPortfolio.MCPStub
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

  describe "deadline" do
    test "a source that runs past its deadline is stopped and marked down" do
      Req.Test.stub(TradingPortfolio.Sources, fn conn ->
        Process.sleep(500)
        Req.Test.json(conn, %{"strategies" => []})
      end)

      started = System.monotonic_time(:millisecond)
      assert {:error, msg} = Fetcher.fetch(:trading_pairs, deadline_ms: 50)
      assert msg =~ "timed out"
      assert System.monotonic_time(:millisecond) - started < 400
    end
  end

  describe "trading_live" do
    @strategies %{"strategies" => [%{"id" => "L1", "title" => "one", "live" => false}]}
    @regime_all %{
      "rows" => [%{"strategy_id" => "L1", "source_app" => "trading_system", "active" => true}]
    }
    @allocation %{"settings" => %{"account_equity" => "12000", "risk_per_trade_pct" => "0.3"}}

    defp fill(id, entry_id \\ nil) do
      %{
        "fill_id" => id,
        "entry_fill_id" => entry_id,
        "r_multiple_net" => if(entry_id, do: "1.0"),
        "filled_at" => "2026-12-21T15:00:00Z",
        "regime_source" => "live",
        "regime_label" => "normal|up"
      }
    end

    defp stub_live(trades) do
      MCPStub.stub(fn
        "list_strategies", _ -> {:json, @strategies}
        "get_expectancy_by_regime_all", _ -> {:json, @regime_all}
        "get_allocation_state", _ -> {:json, @allocation}
        "list_trades", args -> {:json, trades.(args["cursor"])}
      end)
    end

    test "trade history is read across every page" do
      stub_live(fn
        nil ->
          %{"trades" => [fill("e1"), fill("x1", "e1")], "has_more" => true, "next_cursor" => "c2"}

        "c2" ->
          %{"trades" => [fill("e2"), fill("x2", "e2")], "has_more" => false}
      end)

      assert {:ok, %{records: [record], limits: %{account_equity: 12_000.0}}} =
               Fetcher.fetch(:trading_live)

      assert record.version_id == "L1"
      assert Enum.map(record.closes, & &1.trade_id) |> Enum.sort() == ["x1", "x2"]
      assert Enum.all?(record.closes, &(&1.entry_regime == "normal|up"))
    end

    test "a history that never ends fails the source instead of judging a truncated record" do
      stub_live(fn c -> %{"trades" => [], "has_more" => true, "next_cursor" => "#{c}x"} end)

      assert {:error, msg} = Fetcher.fetch(:trading_live)
      assert msg =~ "refusing to judge on a truncated record"
    end

    test "a strategies reply without a list fails the source" do
      MCPStub.stub(fn _, _ -> {:json, %{"oops" => true}} end)
      assert {:error, "unexpected response" <> _} = Fetcher.fetch(:trading_live)
    end
  end

  describe "trading_signal" do
    test "no live label yet: uses the label after trading_signal's last change" do
      MCPStub.stub(fn
        "get_current_regime", _ ->
          {:json, %{"label" => nil}}

        "list_regime_transitions", _ ->
          {:json,
           %{
             "transitions" => [
               %{"session_date" => "2026-12-18", "to_label" => "normal|up"},
               %{"session_date" => "2026-12-23", "to_label" => "normal|up"}
             ]
           }}

        "list_regime_sessions", _ ->
          # The closing label differs from the buffered live label.
          {:json,
           %{"sessions" => [%{"session_date" => "2026-12-23", "regime_label" => "calm|up"}]}}
      end)

      assert {:ok, %{label: "normal|up", source: :last_change, session_date: ~D[2026-12-23]}} =
               Fetcher.fetch(:trading_signal)
    end

    test "no live label and no label change: falls back to the last session's label" do
      MCPStub.stub(fn
        "get_current_regime", _ ->
          {:json, %{"label" => nil}}

        "list_regime_transitions", _ ->
          {:json, %{"transitions" => []}}

        "list_regime_sessions", _ ->
          {:json,
           %{
             "sessions" => [
               %{"session_date" => "2026-12-18", "regime_label" => "stressed|down"},
               %{"session_date" => "2026-12-21", "regime_label" => "normal|up"}
             ]
           }}
      end)

      assert {:ok, %{label: "normal|up"}} = Fetcher.fetch(:trading_signal)
    end

    test "current_regime/0 never falls back to yesterday" do
      MCPStub.stub(fn "get_current_regime", _ -> {:json, %{"not_started" => true}} end)
      assert {:error, "regime signal not started"} = Fetcher.current_regime()
    end
  end
end
