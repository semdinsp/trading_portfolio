defmodule TradingPortfolio.MCP.CallGuardTest do
  use ExUnit.Case, async: true

  alias TradingPortfolio.MCP.CallGuard

  test "the 31st call in a minute is rate limited" do
    id = make_ref()
    refute Enum.any?(1..30, fn _ -> CallGuard.rate_limited?(id, "get_rules") end)
    assert CallGuard.rate_limited?(id, "get_rules")
  end

  test "finished windows are pruned, the current one is kept" do
    id = make_ref()
    CallGuard.rate_limited?(id, "get_plan")
    now = div(System.system_time(:millisecond), 60_000)

    :ets.insert(CallGuard, {{id, "get_plan", now - 5}, 3})
    CallGuard.prune(now)

    assert :ets.lookup(CallGuard, {id, "get_plan", now - 5}) == []
    assert [{_, 1}] = :ets.lookup(CallGuard, {id, "get_plan", now})
  end

  test "a call over its time budget is aborted" do
    assert {:error, :timeout} = CallGuard.run(fn -> Process.sleep(200) end, 20)
  end
end
