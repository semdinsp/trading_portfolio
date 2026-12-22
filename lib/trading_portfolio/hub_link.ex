defmodule TradingPortfolio.HubLink do
  @moduledoc """
  Joins trading_hub's Erlang cluster after boot, so this app shows as
  connected on the hub's /cluster page and is reachable by RPC.

  - Calls `Node.connect(hub_node)` once the app is up and retries with
    backoff (1 s doubling to 60 s) while it returns false.
  - Watches node events, so a hub restart is followed by a reconnect.
  - Never crashes the app or blocks startup: the first attempt runs after
    `init/1` returns, and every failure is only logged.
  - If this node was started without `--name`, distribution is off and
    connecting is impossible: it says so once (with the right command)
    instead of retrying.

  Uses the shared `~/.erlang.cookie`; no cookie is set here. The hub is
  `config :trading_portfolio, :hub_node` (`HUB_NODE` overrides it).
  """
  use GenServer
  require Logger

  @min_backoff 1_000
  @max_backoff 60_000

  def start_link(opts \\ []) do
    case Keyword.get(opts, :name, __MODULE__) do
      nil -> GenServer.start_link(__MODULE__, opts)
      name -> GenServer.start_link(__MODULE__, opts, name: name)
    end
  end

  @doc "The configured hub node."
  def hub_node, do: Application.get_env(:trading_portfolio, :hub_node)

  @doc "Connection facts for /status: never calls the GenServer, so it can't hang."
  def status do
    hub = hub_node()

    %{
      hub_node: hub,
      hub_connected: not is_nil(hub) and hub in Node.list(),
      node_alive: Node.alive?()
    }
  end

  @doc false
  def next_backoff(ms), do: min(ms * 2, @max_backoff)

  @impl true
  def init(opts) do
    state = %{
      hub: Keyword.get(opts, :hub_node, hub_node()),
      connect: Keyword.get(opts, :connect, &Node.connect/1),
      alive?: Keyword.get(opts, :alive?, &Node.alive?/0),
      min_backoff: Keyword.get(opts, :min_backoff, @min_backoff),
      backoff: Keyword.get(opts, :min_backoff, @min_backoff)
    }

    send(self(), :connect)
    {:ok, state}
  end

  @impl true
  def handle_info(:connect, %{hub: nil} = state), do: {:noreply, state}

  def handle_info(:connect, state) do
    cond do
      not state.alive?.() ->
        Logger.warning(
          "HubLink: distribution is off (node #{inspect(Node.self())}), so this app can't join " <>
            "#{state.hub}. Start it with: iex --name trading_portfolio@m6-mini.local -S mix phx.server"
        )

        {:noreply, state}

      state.connect.(state.hub) == true ->
        Logger.info("HubLink: connected to #{state.hub}")
        :net_kernel.monitor_nodes(true)
        {:noreply, %{state | backoff: state.min_backoff}}

      true ->
        Logger.info(
          "HubLink: #{state.hub} not reachable; retrying in #{div(state.backoff, 1000)}s"
        )

        Process.send_after(self(), :connect, state.backoff)
        {:noreply, %{state | backoff: next_backoff(state.backoff)}}
    end
  end

  # The hub went away (restart, network): reconnect with the same backoff.
  def handle_info({:nodedown, node}, %{hub: node} = state) do
    Logger.warning("HubLink: lost #{node}; reconnecting")
    :net_kernel.monitor_nodes(false)
    Process.send_after(self(), :connect, state.min_backoff)
    {:noreply, %{state | backoff: state.min_backoff}}
  end

  def handle_info({:nodedown, _}, state), do: {:noreply, state}
  def handle_info({:nodeup, _}, state), do: {:noreply, state}
end
