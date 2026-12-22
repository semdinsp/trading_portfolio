defmodule TradingPortfolio.HubLinkTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog
  alias TradingPortfolio.HubLink

  defp start(opts) do
    test = self()
    connect = Keyword.get(opts, :connect, fn node -> send(test, {:connect, node}) && true end)

    start_supervised!(
      {HubLink,
       [name: nil, hub_node: :hub@test, connect: connect, min_backoff: 10] ++
         Keyword.drop(opts, [:connect])}
    )
  end

  test "connects to the configured hub after boot" do
    start(alive?: fn -> true end)
    assert_receive {:connect, :hub@test}
  end

  test "retries with backoff while the hub is unreachable, then stops retrying" do
    test = self()
    {:ok, attempts} = Agent.start_link(fn -> 0 end)

    connect = fn node ->
      n = Agent.get_and_update(attempts, &{&1 + 1, &1 + 1})
      send(test, {:attempt, node, n})
      n >= 3
    end

    capture_log(fn ->
      start(alive?: fn -> true end, connect: connect)
      assert_receive {:attempt, :hub@test, 3}, 1_000
      refute_receive {:attempt, _, 4}, 100
    end)
  end

  test "without --name it says how to start the node and never tries to connect" do
    log =
      capture_log(fn ->
        start(alive?: fn -> false end)
        refute_receive {:connect, _}, 100
      end)

    assert log =~ "iex --name trading_portfolio@m6-mini.local"
  end

  test "backoff doubles up to a minute" do
    assert HubLink.next_backoff(1_000) == 2_000
    assert HubLink.next_backoff(40_000) == 60_000
  end

  test "status reports the hub and whether this node is connected" do
    assert %{hub_node: :trading_hub@localhost, hub_connected: false, node_alive: false} =
             HubLink.status()

    assert TradingPortfolio.StatusExtension.extra_metrics() == HubLink.status()
  end
end
