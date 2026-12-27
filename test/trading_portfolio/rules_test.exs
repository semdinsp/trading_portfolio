defmodule TradingPortfolio.RulesTest do
  use ExUnit.Case, async: true

  alias TradingPortfolio.Rules

  # Changing a threshold changes the fingerprint. If this fails, bump
  # Rules.version/0 and update both pins together: stored plans name the
  # version that produced them.
  test "rules are pinned to their version" do
    assert Rules.version() == "2026-12-26.1"
    assert Rules.fingerprint() == "cea4b9fd05e7bc91"
  end

  test "the action table" do
    assert Rules.action(:live, :strong) == :keep
    assert Rules.action(:live, :leaning) == :keep
    assert Rules.action(:live, :thin) == nil
    assert Rules.action(:live, :negative) == :consider_pausing
    assert Rules.action(:paper, :strong) == :candidate
    assert Rules.action(:paper, :leaning) == :watch
    assert Rules.action(:paper, :thin) == nil
    assert Rules.action(:paper, :negative) == nil
  end

  test "every threshold has a description" do
    assert Enum.sort(Map.keys(Rules.descriptions())) == Enum.sort(Map.keys(Rules.params()))
  end

  test "discovery is never screened" do
    refute :discovery in Rules.get(:paper_stages)
  end
end
