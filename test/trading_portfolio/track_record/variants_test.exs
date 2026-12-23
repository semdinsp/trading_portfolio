defmodule TradingPortfolio.TrackRecord.VariantsTest do
  use ExUnit.Case, async: true

  alias TradingPortfolio.TrackRecord.Variants

  # Stored-plan JSON as the 08:45 step writes it (string keys and values).
  defp plan(fit? \\ true) do
    rows = [
      %{"version_id" => "s", "level" => "strong", "regime_fit" => "fits"},
      %{"version_id" => "l", "level" => "leaning", "regime_fit" => "fits"},
      %{"version_id" => "o", "level" => "thin", "regime_fit" => "off_regime"},
      %{"version_id" => "u", "level" => "thin", "regime_fit" => "unproven"},
      %{"version_id" => "n", "level" => "negative", "regime_fit" => "off_regime"}
    ]

    %{"live_now" => if(fit?, do: rows, else: Enum.map(rows, &Map.delete(&1, "regime_fit")))}
  end

  defp result(r_by_id, opts \\ []) do
    %{
      counted: Keyword.get(opts, :counted, true),
      risk_unit: Keyword.get(opts, :risk_unit, 10.0),
      strategies: for({id, r} <- r_by_id, do: %{"version_id" => id, "r_sum" => r})
    }
  end

  test "each variant switches on its own subset of what was running" do
    sets = Variants.sets(plan())

    assert sets.all_running == MapSet.new(~w(s l o u n))
    assert sets.pause_negative == MapSet.new(~w(s l o u))
    assert sets.skip_off_regime == MapSet.new(~w(s l u))
    assert sets.fits_today == MapSet.new(~w(s l))
    assert sets.strong_today == MapSet.new(~w(s))
    assert sets.nothing == MapSet.new()
  end

  test "a plan without regime fit can't score skip off-regime; no live_now scores nothing" do
    assert Variants.sets(plan(false)).skip_off_regime == nil
    assert Variants.sets(plan(false)).fits_today == MapSet.new(~w(s l))
    assert Variants.sets(%{"live_now" => nil}) |> Map.values() |> Enum.all?(&is_nil/1)
  end

  test "a session's score is its strategies' net R times the risk unit" do
    # "x" traded but wasn't running at 08:45: in no variant.
    s = Variants.score(plan(), result(%{"s" => 1.0, "o" => -2.0, "n" => -0.5, "x" => 9.0}))

    assert s.all_running == -15.0
    assert s.pause_negative == -10.0
    assert s.skip_off_regime == 10.0
    assert s.fits_today == 10.0
    assert s.strong_today == 10.0
    assert s.nothing == 0.0
  end

  test "the board ranks by total over sessions every variant can score; others are counted as skipped" do
    pairs = [
      {plan(), result(%{"s" => 1.0, "o" => -2.0})},
      {plan(), result(%{"s" => -1.0, "u" => 3.0})},
      # Not counted: never on the board.
      {plan(), result(%{"s" => 100.0}, counted: false)},
      # Predates regime fit: skipped.
      {plan(false), result(%{"s" => 50.0})}
    ]

    board = Variants.board(pairs)
    assert board.sessions == 2
    assert board.skipped == 1

    by_key = Map.new(board.rows, &{&1.key, &1})
    assert by_key.skip_off_regime.total == 30.0
    assert by_key.skip_off_regime.worst == 10.0
    assert by_key.all_running.worst == -10.0
    assert by_key.skip_off_regime.per_session == 15.0
    assert by_key.all_running.total == 10.0
    assert by_key.strong_today.total == 0.0
    assert board.leader == :skip_off_regime
    assert hd(board.rows).key == :skip_off_regime
  end

  test "with nothing counted there is no leader" do
    board = Variants.board([])
    assert board.sessions == 0
    assert board.leader == nil
    assert Enum.all?(board.rows, &is_nil(&1.per_session))
  end
end
