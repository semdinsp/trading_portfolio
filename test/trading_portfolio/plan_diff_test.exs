defmodule TradingPortfolio.PlanDiffTest do
  use ExUnit.Case, async: true

  alias TradingPortfolio.{Plan, PlanDiff}
  import TradingPortfolio.Fixtures

  test "no earlier plan: nothing to compare" do
    assert PlanDiff.diff(nil, Plan.build(sources([live_record("a", 0.4)]), regime())) == nil
  end

  test "the same results: no changes" do
    plan = Plan.build(sources([live_record("a", 0.4)]), regime())
    diff = PlanDiff.diff(plan, plan)
    assert PlanDiff.empty?(diff)
    refute diff.rules_changed
  end

  test "a level and suggestion change, a new strategy, and a rules change" do
    old = Plan.build(sources([live_record("a", 0.4)]), regime())
    new = Plan.build(sources([live_record("a", -0.4), live_record("b", 0.4)]), regime())
    diff = PlanDiff.diff(%{old | rules_version: "old"}, new)

    refute PlanDiff.empty?(diff)
    assert diff.rules_changed == %{from: "old", to: new.rules_version}

    assert [%{row: %{record: %{version_id: "a"}}, from: %{action: :keep}, to: to}] =
             diff.live.changed

    assert to.action == :consider_pausing
    assert [%{record: %{version_id: "b"}}] = diff.live.added
    assert diff.live.removed == []
  end

  test "trading_live down on either day: live changes unknown, not empty" do
    old =
      Plan.build(sources([live_record("a", 0.4)], %{trading_live: {:error, "down"}}), regime())

    new = Plan.build(sources([live_record("a", 0.4)]), regime())
    assert PlanDiff.diff(old, new).live == nil
  end
end
