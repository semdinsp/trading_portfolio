defmodule TradingPortfolio.ReadOnlyTest do
  @moduledoc """
  Advisory only. Fails if any client — this app calling a sibling, or
  anyone calling this app — can reach a write tool or a non-GET route.
  """
  use ExUnit.Case, async: true

  alias TradingPortfolio.Sources.{McpClient, ReadOnly, RestClient}

  describe "outbound: this app calling sibling apps" do
    test "no allowlisted MCP tool is a write" do
      for {app, tools} <- ReadOnly.mcp_tools(), tool <- tools do
        refute ReadOnly.write_like?(tool), "#{app}.#{tool} looks like a write tool"
      end
    end

    test "known sibling write tools are refused without any request" do
      Req.Test.stub(TradingPortfolio.Sources, fn _conn ->
        flunk("a refused call must not reach the network")
      end)

      writes = [
        trading_live:
          ~w(kill_strategy activate_strategy set_strategy_live update_strategy_settings
                         promote_options_version update_symbol_exposure close_set_run),
        trading_signal:
          ~w(start_signal stop_signal create_signal_definition queue_signal_backtest),
        trading_system: ~w(promote_version deactivate_version fork_version),
        trading_options_sim: ~w(activate_version promote_version),
        trading_pairs: ~w(activate_strategy deactivate_strategy promote_strategy)
      ]

      for {app, tools} <- writes, tool <- tools do
        assert ReadOnly.write_like?(tool), "#{tool} should be recognised as a write"
        assert McpClient.call(app, tool, %{}) == {:error, :not_allowed}
      end
    end

    test "REST paths that are not allowlisted are refused without any request" do
      Req.Test.stub(TradingPortfolio.Sources, fn _conn ->
        flunk("a refused call must not reach the network")
      end)

      for {app, path} <- [
            trading_system: "/api/v1/versions/abc/promote",
            trading_options_sim: "/api/v1/versions/abc/activate",
            trading_pairs: "/api/v1/strategies/abc/deactivate",
            trading_system: "/api/v1/runs/abc"
          ] do
        assert RestClient.get(app, path) == {:error, :not_allowed}
      end
    end

    test "the REST client can only issue GET" do
      Req.Test.stub(TradingPortfolio.Sources, fn conn ->
        assert conn.method == "GET"
        Req.Test.json(conn, %{"ok" => true})
      end)

      assert {:ok, _} = RestClient.get(:trading_pairs, "/api/v1/versions/abc/regime_edge")

      exported = RestClient.__info__(:functions)
      assert Enum.all?(exported, fn {name, _} -> name == :get end), inspect(exported)
    end

    test "MCP client only ever sends initialize, initialized and tools/call" do
      test_pid = self()

      Req.Test.stub(TradingPortfolio.Sources, fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        msg = Jason.decode!(body)
        send(test_pid, {:mcp, msg["method"], get_in(msg, ["params", "name"])})

        case msg["method"] do
          "initialize" ->
            conn
            |> Plug.Conn.put_resp_header("mcp-session-id", "s1")
            |> Req.Test.json(%{"jsonrpc" => "2.0", "id" => 1, "result" => %{}})

          "tools/call" ->
            Req.Test.json(conn, %{
              "jsonrpc" => "2.0",
              "id" => 2,
              "result" => %{
                "content" => [%{"type" => "text", "text" => ~s({"label":"normal|up"})}]
              }
            })

          _ ->
            Plug.Conn.send_resp(conn, 202, "")
        end
      end)

      assert {:ok, %{"label" => "normal|up"}} =
               McpClient.call(:trading_signal, "get_current_regime")

      assert_received {:mcp, "initialize", nil}
      assert_received {:mcp, "notifications/initialized", nil}
      assert_received {:mcp, "tools/call", "get_current_regime"}
    end
  end

  describe "inbound: clients calling this app" do
    test "every route is GET, except the MCP transport and the status plug" do
      for route <- Phoenix.Router.routes(TradingPortfolioWeb.Router) do
        forward? = route.plug in [Anubis.Server.Transport.StreamableHTTP.Plug, AppStatus.Plug]

        assert route.verb == :get or (route.verb == :* and forward?),
               "#{route.verb} #{route.path} is not a GET route"
      end
    end

    test "every MCP tool requires mcp:read only and has a read-like name" do
      components = TradingPortfolio.MCP.Server.__components__(:tool)
      assert components != []

      for c <- components do
        refute ReadOnly.write_like?(c.name), "#{c.name} looks like a write tool"

        assert c.handler.__scopes__() == ["mcp:read"],
               "#{c.name}: #{inspect(c.handler.__scopes__())}"
      end
    end

    test "no token scope can authorise a write" do
      assert TradingPortfolio.ApiTokens.ApiToken.scopes() == ~w(api:read mcp:read)
    end
  end
end
