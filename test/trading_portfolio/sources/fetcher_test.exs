defmodule TradingPortfolio.Sources.FetcherTest do
  use ExUnit.Case, async: true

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
end
