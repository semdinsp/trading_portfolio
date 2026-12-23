defmodule TradingPortfolio.Evidence.EligibilityTest do
  use ExUnit.Case, async: true

  alias TradingPortfolio.Evidence.{Close, Eligibility}
  alias TradingPortfolio.Evidence.Eligibility.Cell

  @regime "normal|up"

  # `per_session` closes on each of `sessions` consecutive days, with R
  # from `r_fun.(day_index, close_index)`.
  defp closes(sessions, per_session, r_fun, opts \\ []) do
    regime = Keyword.get(opts, :regime, @regime)
    start = Keyword.get(opts, :start, ~D[2026-10-01])

    for d <- 0..(sessions - 1), i <- 0..(per_session - 1) do
      %Close{
        app: Keyword.get(opts, :app, :trading_live),
        version_id: Keyword.get(opts, :version_id, "v1"),
        session_date: Date.add(start, d),
        entry_regime: regime,
        r: r_fun.(d, i) * 1.0,
        r_unit: :stop_distance,
        churn?: Keyword.get(opts, :churn?, false)
      }
    end
  end

  describe "sample floor" do
    test "23 closes over 2 sessions is Thin, whatever its E(R)" do
      cs =
        closes(1, 12, fn _, _ -> 5.0 end) ++
          closes(1, 11, fn _, _ -> 5.0 end, start: ~D[2026-11-01])

      cell = Eligibility.from_closes(cs)[@regime]

      assert cell.closes == 23
      assert cell.sessions == 2
      assert cell.level == :thin
      assert hd(cell.reasons) =~ "23 closes over 2 sessions"
    end

    test "10 sessions but 19 closes is Thin" do
      cs = closes(10, 2, fn _, _ -> 1.0 end) |> Enum.drop(1)
      assert Eligibility.from_closes(cs)[@regime].level == :thin
    end
  end

  describe "levels" do
    test "consistently positive sessions are Strong" do
      cs = closes(12, 2, fn d, _ -> 0.5 + rem(d, 3) * 0.1 end)
      cell = Eligibility.from_closes(cs)[@regime]

      assert cell.level == :strong
      assert cell.lcb95_adjusted > 0
      assert cell.basis == :trades
    end

    test "positive but noisy is Leaning" do
      cs = closes(12, 2, fn d, _ -> if rem(d, 2) == 0, do: 2.0, else: -1.6 end)
      cell = Eligibility.from_closes(cs)[@regime]

      assert cell.blended_mean > 0
      assert cell.lcb95_adjusted <= 0
      assert cell.level == :leaning
    end

    test "negative blended mean is Negative" do
      cs = closes(12, 2, fn _, _ -> -0.3 end)
      cell = Eligibility.from_closes(cs)[@regime]
      assert cell.level == :negative
      assert Enum.any?(cell.reasons, &(&1 =~ "blended mean"))
    end
  end

  describe "averaging by session" do
    test "a session's value is the mean of its closes, not their count" do
      # Day 0: 10 closes at +1; days 1..9: one close at -0.1 each.
      cs =
        closes(1, 10, fn _, _ -> 1.0 end) ++
          closes(9, 1, fn _, _ -> -0.1 end, start: ~D[2026-10-02])

      by_session = Eligibility.session_values(cs)
      assert map_size(by_session) == 10
      assert by_session[~D[2026-10-01]] == 1.0
      assert_in_delta Eligibility.mean(Map.values(by_session)), (1.0 - 0.9) / 10, 1.0e-9
    end
  end

  describe "shrinkage" do
    test "regime mean is pulled toward the overall session mean with weight 10" do
      assert Eligibility.shrink(1.0, 10, 0.0, 10) == 0.5
      assert Eligibility.shrink(2.0, 30, 0.0, 10) == 1.5
    end

    test "a strong regime inside a negative version shrinks toward the negative overall" do
      good = closes(10, 2, fn _, _ -> 0.2 end)

      bad =
        closes(30, 2, fn _, _ -> -0.5 end, regime: "stressed|down", start: ~D[2026-08-01])

      cell = Eligibility.from_closes(good ++ bad)[@regime]
      # overall = (10*0.2 + 30*-0.5)/40 = -0.325; shrunk = (10*0.2 + 10*-0.325)/20
      assert_in_delta cell.overall_mean, -0.325, 1.0e-9
      assert_in_delta cell.blended_mean, -0.0625, 1.0e-9
      assert cell.level == :negative
    end
  end

  describe "entry regime only" do
    test "closes are bucketed by entry_regime; Close has no closing-label field" do
      refute Map.has_key?(
               %Close{
                 app: :a,
                 version_id: "v",
                 session_date: ~D[2026-12-21],
                 entry_regime: "x",
                 r: 0.0,
                 r_unit: :stop_distance
               },
               :closing_regime
             )

      refute Map.has_key?(
               %Close{
                 app: :a,
                 version_id: "v",
                 session_date: ~D[2026-12-21],
                 entry_regime: "x",
                 r: 0.0,
                 r_unit: :stop_distance
               },
               :regime_label
             )
    end

    test "a report labelled by anything other than entry is refused" do
      assert_raise ArgumentError, ~r/only entry-labelled/, fn ->
        Eligibility.from_report(%{label_basis: "session_close"})
      end
    end

    test "unlabelled closes count toward the overall mean but get no cell" do
      cs = closes(12, 2, fn _, _ -> 1.0 end, regime: "uncategorized")
      assert Eligibility.from_closes(cs) == %{}
    end
  end

  test "churn closes are dropped before any statistic" do
    cs = closes(12, 2, fn _, _ -> 0.5 end) ++ closes(12, 5, fn _, _ -> -9.0 end, churn?: true)
    cell = Eligibility.from_closes(cs)[@regime]
    assert cell.closes == 24
    assert cell.level == :strong
  end

  test "mixing two records raises instead of pooling" do
    cs =
      closes(2, 1, fn _, _ -> 1.0 end) ++ closes(2, 1, fn _, _ -> 1.0 end, app: :trading_system)

    assert_raise ArgumentError, ~r/mixed records/, fn -> Eligibility.from_closes(cs) end
  end

  test "fragile: positive only because of its best 3 sessions" do
    cs =
      closes(3, 2, fn _, _ -> 6.0 end) ++ closes(9, 2, fn _, _ -> -0.2 end, start: ~D[2026-11-01])

    cell = Eligibility.from_closes(cs)[@regime]

    assert cell.level in [:strong, :leaning]
    assert cell.fragile? == true
    assert Enum.any?(cell.reasons, &(&1 =~ "without its best 3 sessions"))
  end

  describe "Bonferroni z, matching trading_system's regime_edge_z/1" do
    test "k <= 1 is 1.645; larger k widens the bound" do
      assert Eligibility.z_adjusted(0) == 1.645
      assert Eligibility.z_adjusted(1) == 1.645
      assert Eligibility.z_adjusted(2) == 1.96
      assert_in_delta Eligibility.z_adjusted(9), 2.539, 0.002
    end
  end

  describe "cross_check/2" do
    defp cell(app, closes, shrunk) do
      %Cell{
        app: app,
        version_id: "v",
        regime: @regime,
        closes: closes,
        sessions: 12,
        blended_mean: shrunk,
        level: :strong,
        reasons: []
      }
    end

    test "signs disagreeing with 20+ closes on both sides caps both at Thin" do
      {p, l} =
        Eligibility.cross_check(cell(:trading_system, 40, 0.3), cell(:trading_live, 20, -0.1))

      assert p.level == :thin and l.level == :thin
      assert hd(p.reasons) =~ "disagree on sign"
    end

    test "fewer than 20 closes on one side leaves both alone" do
      {p, l} =
        Eligibility.cross_check(cell(:trading_system, 40, 0.3), cell(:trading_live, 19, -0.1))

      assert p.level == :strong and l.level == :strong
    end
  end

  test "screening summary counts what could pass by luck" do
    cells =
      for i <- 1..40,
          do: %Cell{app: :a, version_id: "v#{i}", closes: 25, sessions: 12, level: :thin}

    s = Eligibility.screening_summary(cells)
    assert s.versions_screened == 40
    assert s.cells_with_full_sample == 40
    assert s.could_pass_by_luck == 2.0
  end

  test "missing counts never pass the floor" do
    refute Eligibility.meets_floor?(nil, nil)
    refute Eligibility.meets_floor?(40, nil)
  end

  test "a record whose every close is churn has no cells" do
    closes =
      for d <- 0..11, _ <- 1..2 do
        %TradingPortfolio.Evidence.Close{
          app: :trading_live,
          version_id: "v",
          session_date: Date.add(~D[2026-10-01], d),
          entry_regime: "normal|up",
          r: 1.0,
          r_unit: :stop_distance,
          churn?: true
        }
      end

    assert Eligibility.from_closes(closes) == %{}
  end
end
