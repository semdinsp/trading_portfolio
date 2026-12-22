defmodule TradingPortfolio.Sources.RestClient do
  @moduledoc """
  GET-only client for the paper apps' `/api/v1`. There is no function here
  that can issue any other verb, and every path is checked against
  `TradingPortfolio.Sources.ReadOnly` before a request is built.
  """

  alias TradingPortfolio.Sources
  alias TradingPortfolio.Sources.ReadOnly

  @spec get(atom(), String.t(), keyword() | map()) :: {:ok, term()} | {:error, term()}
  def get(app, path, params \\ []) do
    cfg = Sources.config(app)

    cond do
      not ReadOnly.rest_allowed?(app, path) ->
        {:error, :not_allowed}

      cfg[:api_token] in [nil, ""] ->
        {:error, "no API token configured for #{app}"}

      true ->
        [
          url: cfg[:api_url] <> path,
          method: :get,
          params: params,
          headers: [{"authorization", "Bearer " <> cfg[:api_token]}],
          receive_timeout: Sources.timeout(),
          retry: false,
          redirect: false
        ]
        |> Req.new()
        |> Req.merge(Application.get_env(:trading_portfolio, :sources_req_options, []))
        |> Req.request()
        |> case do
          {:ok, %Req.Response{status: 200, body: body}} ->
            {:ok, body}

          {:ok, %Req.Response{status: 401}} ->
            {:error, "unauthorized (401): check the token"}

          {:ok, %Req.Response{status: 403}} ->
            {:error, "forbidden (403): token lacks #{read_scope(app)}"}

          {:ok, %Req.Response{status: 404}} ->
            {:error, :not_found}

          {:ok, %Req.Response{status: status}} ->
            {:error, "HTTP #{status}"}

          {:error, exception} ->
            {:error, "unreachable: #{Exception.message(exception)}"}
        end
    end
  end

  defp read_scope(:trading_pairs), do: "api:read"
  defp read_scope(_app), do: "strategies:read"
end
