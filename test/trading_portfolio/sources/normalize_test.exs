defmodule TradingPortfolio.Sources.NormalizeTest do
  use ExUnit.Case, async: true

  alias TradingPortfolio.Evidence.Eligibility
  alias TradingPortfolio.Sources.Normalize

  # Shapes copied from trading_system serializer.ex:886-944.
  @system_report %{
    "version_id" => "sys-v1",
    "label_basis" => "entry",
    "r_basis" => "net",
    "z" => 1.645,
    "z_adjusted" => 1.96,
    "k" => 2,
    "window_start" => "2026-09-08",
    "window_end" => "2026-12-19",
    "overall" => %{
      "n_closes" => 80,
      "n_sessions" => 40,
      "mean_session_r" => 0.05,
      "sd_session_r" => 0.4,
      "lcb95" => -0.05
    },
    "buckets" => [
      %{
        "regime_label" => "normal|up",
        "n_closes" => 40,
        "n_sessions" => 20,
        "mean_session_r" => 0.3,
        "sd_session_r" => 0.3,
        "lcb95" => 0.19,
        "lcb95_adjusted" => 0.168,
        "meets_floor" => true,
        "passed_on" => "lcb_adjusted"
      },
      %{
        "regime_label" => "calm|chop",
        "n_closes" => 8,
        "n_sessions" => 5,
        "mean_session_r" => 1.2,
        "sd_session_r" => 0.2,
        "lcb95" => 1.05,
        "lcb95_adjusted" => 1.02,
        "meets_floor" => false,
        "passed_on" => nil
      },
      %{
        "regime_label" => "uncategorized",
        "n_closes" => 30,
        "n_sessions" => 15,
        "mean_session_r" => -0.1,
        "sd_session_r" => 0.3,
        "lcb95" => -0.2,
        "lcb95_adjusted" => -0.25,
        "meets_floor" => true,
        "passed_on" => nil
      }
    ]
  }

  # trading_options_sim sim.ex:2453-2532: lcb95 is already adjusted; no sd.
  @options_report %{
    "version_id" => "opt-v1",
    "label_basis" => "entry",
    "r_basis" => "net",
    "has_edge" => false,
    "window" => %{"start" => "2026-09-01", "end" => "2026-12-19"},
    "overall" => %{
      "n_closes" => 50,
      "n_sessions" => 25,
      "mean_session_r" => 0.1,
      "sd_session_r" => 0.8
    },
    "k" => 1,
    "edges" => [],
    "buckets" => [
      %{
        "regime_label" => "normal|up",
        "n_closes" => 30,
        "n_sessions" => 16,
        "mean_session_r" => 0.25,
        "lcb95" => -0.08,
        "z" => 1.645
      }
    ]
  }

  test "trading_system: takes lcb95_adjusted, not lcb95" do
    {:ok, report} = Normalize.regime_report(:trading_system, @system_report)
    cells = Eligibility.from_report(report)

    assert cells["normal|up"].lcb95_adjusted == 0.168
    assert cells["normal|up"].level == :strong
    assert cells["normal|up"].r_unit == :stop_distance
    assert cells["calm|chop"].level == :thin
    refute Map.has_key?(cells, "uncategorized")
  end

  test "trading_system: a window starting before live entry labels is capped at Thin" do
    {:ok, report} =
      Normalize.regime_report(
        :trading_system,
        Map.put(@system_report, "window_start", "2026-08-20")
      )

    cell = Eligibility.from_report(report)["normal|up"]
    assert cell.level == :thin
    assert Enum.any?(cell.reasons, &(&1 =~ "backfilled"))
  end

  test "trading_options_sim: its lcb95 is the adjusted bound; sd is backed out" do
    {:ok, report} = Normalize.regime_report(:trading_options_sim, @options_report)
    [b] = report.buckets

    assert b.lcb95_adjusted == -0.08
    assert_in_delta b.sd, (0.25 + 0.08) * :math.sqrt(16) / 1.645, 1.0e-9
    assert report.r_unit == :premium_at_risk

    cell = Eligibility.from_report(report)["normal|up"]
    # blended = (16*0.25 + 10*0.1)/26 > 0, bound <= 0
    assert cell.level == :leaning
    assert cell.fragile? == :unknown
  end

  test "a report not labelled by entry is refused" do
    assert {:error, msg} =
             Normalize.regime_report(
               :trading_pairs,
               Map.put(@options_report, "label_basis", "close")
             )

    assert msg =~ "not \"entry\""
  end

  test "stages: test_portfolio is promoted in every paper app" do
    assert Normalize.stage("test_portfolio") == :promoted
    assert Normalize.stage("quarantine") == :quarantine
    assert Normalize.stage("discovery") == :discovery
  end

  describe "trading_live fills" do
    @strategy %{version_id: "live-1", source_version_id: "sys-v1", direction: "long"}

    test "the entry regime comes from the opening fill, never the closing row" do
      fills = [
        %{
          "fill_id" => "open-1",
          "entry_fill_id" => nil,
          "regime_label" => "normal|up",
          "regime_source" => "live",
          "fill_price" => "100.0",
          "risk_at_entry" => "50.0",
          "filled_at" => "2026-12-19T15:00:00Z"
        },
        %{
          "fill_id" => "close-1",
          "entry_fill_id" => "open-1",
          "regime_label" => nil,
          "r_multiple_net" => "0.8",
          "realized_pnl_net" => "40.0",
          "realized_pnl_gross" => "42.0",
          "filled_at" => "2026-12-19T19:00:00Z",
          "entered_at" => "2026-12-19T15:00:00Z",
          "symbol" => "AAPL",
          "quantity" => "10",
          "multiplier" => nil
        }
      ]

      [close] = Normalize.live_closes(@strategy, fills)

      assert close.entry_regime == "normal|up"
      assert close.r == 0.8
      assert close.entry_price == 100.0
      assert close.risk_dollars == 50.0
      assert close.multiplier == 1.0
      assert close.simulated? == false
      assert close.side == :long
      # 15:00Z is 10:00 in New York: same session date.
      assert close.session_date == ~D[2026-12-19]
    end

    test "a backfilled (end-of-session) label is not entry evidence" do
      fills = [
        %{
          "fill_id" => "open-1",
          "entry_fill_id" => nil,
          "regime_label" => "normal|up",
          "regime_source" => "backfilled",
          "filled_at" => "2026-08-19T15:00:00Z"
        },
        %{
          "fill_id" => "close-1",
          "entry_fill_id" => "open-1",
          "r_multiple_net" => "0.8",
          "entered_at" => "2026-08-19T15:00:00Z",
          "filled_at" => "2026-08-19T19:00:00Z"
        }
      ]

      [close] = Normalize.live_closes(@strategy, fills)
      assert close.entry_regime == nil
    end

    test "a deactivated strategy is not live; one without rows has unknown activity" do
      [killed, fresh] =
        Normalize.live_strategies(
          [%{"id" => "k", "live" => true}, %{"id" => "f", "live" => true}],
          [%{"strategy_id" => "k", "active" => false}, %{"strategy_id" => "f"}]
        )

      assert killed.live? == false
      assert fresh.live? == true
      assert fresh.active == nil
    end

    test "an active simulated strategy is running, marked simulated" do
      [sim, real] =
        Normalize.live_strategies(
          [%{"id" => "s", "live" => false}, %{"id" => "r", "live" => true}],
          [%{"strategy_id" => "s", "active" => true}, %{"strategy_id" => "r", "active" => true}]
        )

      assert {sim.live?, sim.mode} == {true, :simulated}
      assert {real.live?, real.mode} == {true, :live}
    end

    test "an evening UTC entry belongs to the New York session date" do
      fills = [
        %{
          "fill_id" => "c",
          "entry_fill_id" => "missing",
          "r_multiple_net" => "0.1",
          "entered_at" => "2026-12-20T01:30:00Z",
          "filled_at" => "2026-12-20T02:00:00Z"
        }
      ]

      [close] = Normalize.live_closes(@strategy, fills)
      assert close.session_date == ~D[2026-12-19]
      # No opening fill: unlabelled, counts toward the overall mean only.
      assert close.entry_regime == nil
    end
  end

  test "no live label: the last labelled session is the last known label" do
    assert {:error, _} = Normalize.current_regime(%{"label" => nil})

    {:ok, r} =
      Normalize.last_session_regime(%{
        "sessions" => [
          %{"session_date" => "2026-12-18", "regime_label" => "calm|up"},
          %{"session_date" => "2026-12-19", "regime_label" => "normal|chop"},
          %{"session_date" => "2026-12-21", "regime_label" => nil}
        ]
      })

    assert r.label == "normal|chop"
    assert r.session_date == ~D[2026-12-19]
    assert r.source == :last_session

    assert {:error, _} = Normalize.last_session_regime(%{"sessions" => []})
  end

  test "no live label: the last label change's to_label is the last known label" do
    {:ok, r} =
      Normalize.last_change_regime(%{
        "transitions" => [
          %{"session_date" => "2026-12-18", "to_label" => "normal|up", "label_since" => "x"},
          %{"session_date" => "2026-12-23", "to_label" => "calm|up"},
          %{"session_date" => "2026-12-24", "to_label" => nil}
        ]
      })

    assert r.label == "calm|up"
    assert r.session_date == ~D[2026-12-23]
    assert r.source == :last_change

    assert {:error, _} = Normalize.last_change_regime(%{"transitions" => []})
    assert {:error, _} = Normalize.last_change_regime(%{})
  end

  test "allocation limits are fractions of equity" do
    {:ok, limits} =
      Normalize.allocation_limits(%{
        "settings" => %{
          "account_equity" => "7000",
          "risk_per_trade_pct" => "0.30",
          "max_open_risk_pct" => "2.0",
          "max_gross_notional_pct" => "100"
        },
        "buckets" => [
          %{
            "name" => "options",
            "max_open_risk_pct" => "1.0",
            "max_gross_notional_pct" => "10",
            "max_positions" => 2
          }
        ]
      })

    assert limits.account_equity == 7000.0
    assert_in_delta limits.risk_per_trade, 0.003, 1.0e-12
    assert_in_delta hd(limits.buckets).max_gross_notional, 0.10, 1.0e-12
  end

  test "net liquidation keeps its currency" do
    assert {:ok, %{value: 16234.5, currency: "CAD"}} =
             Normalize.net_liquidation(%{
               "active_account_id" => "U1",
               "active_balances" => %{
                 "NetLiquidation" => %{"value" => "16234.50", "currency" => "CAD"}
               }
             })

    assert {:error, _} = Normalize.net_liquidation(%{"active_balances" => %{}})
  end

  test "account_equity reads the base currency's USD rate, nil when trading_risk has none" do
    body = %{
      "account_id" => "U1",
      "base_currency" => "CAD",
      "net_liquidation" => "12058.59",
      "fx_to_usd" => %{"CAD" => "0.69702", "USD" => "1"},
      "fx_as_of" => "2026-12-23T04:40:39Z"
    }

    assert {:ok, %{value: 12058.59, currency: "CAD", usd_rate: 0.69702}} =
             Normalize.account_equity(body)

    assert {:ok, %{usd_rate: nil}} =
             Normalize.account_equity(put_in(body, ["fx_to_usd", "CAD"], nil))

    assert {:error, _} = Normalize.account_equity(%{"net_liquidation" => nil})
  end

  describe "current_regime/1 (feeds the after-the-open check)" do
    test "a label is read with its session and evaluation time" do
      assert {:ok, %{label: "normal|up", session_date: ~D[2026-12-21], source: :current} = r} =
               Normalize.current_regime(%{
                 "label" => "normal|up",
                 "session_date" => "2026-12-21",
                 "evaluated_at" => "2026-12-21T14:35:00Z"
               })

      assert %DateTime{} = r.evaluated_at
    end

    test "not started, a blank label, a nil label or an unknown shape is never a label" do
      for raw <- [
            %{"not_started" => true},
            %{"label" => ""},
            %{"label" => nil},
            %{"regime" => "normal|up"},
            []
          ],
          do: assert({:error, _} = Normalize.current_regime(raw), inspect(raw))
    end
  end
end
