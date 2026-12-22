defmodule TradingPortfolio.Snapshots do
  @moduledoc """
  Append-only record of every source read. One `snapshot_runs` row per
  fetch, one `source_snapshots` row per source (status, error, payload).
  There is no update function, and a database trigger refuses UPDATE on
  both tables: old data is never rewritten, and a failed source is stored
  as failed, never filled from an earlier run.
  """

  import Ecto.Query

  alias TradingPortfolio.Repo
  alias TradingPortfolio.Rules
  alias TradingPortfolio.Snapshots.{Run, SourceSnapshot}

  @doc """
  Store one fetch. `sources` is `Fetcher.fetch_all/0`'s result; `kind` is
  e.g. `"pre_open"`, `"confirm"`, `"post_close"` or `"manual"`.
  """
  def record(sources, kind, opts \\ []) do
    now = opts |> Keyword.get(:now, DateTime.utc_now()) |> stored_time()

    regime =
      case Map.get(sources, :trading_signal) do
        {:ok, r} -> r
        _ -> %{}
      end

    Repo.transaction(fn ->
      run =
        Repo.insert!(%Run{
          taken_at: now,
          kind: kind,
          rules_version: Rules.version(),
          rules_fingerprint: Rules.fingerprint(),
          regime_label: regime[:label],
          regime_session_date: regime[:session_date]
        })

      for {app, result} <- sources do
        {status, error, payload, term} =
          case result do
            {:ok, data} -> {"ok", nil, encodable(data), :erlang.term_to_binary(data)}
            {:error, reason} -> {"down", to_string_error(reason), nil, nil}
          end

        Repo.insert!(%SourceSnapshot{
          run_id: run.id,
          app: Atom.to_string(app),
          status: status,
          error: error,
          payload: payload,
          term: term
        })
      end

      run
    end)
  end

  @doc "The latest run with its per-source statuses (payloads not loaded)."
  def latest_run do
    case latest() do
      nil ->
        nil

      run ->
        statuses =
          SourceSnapshot
          |> where(run_id: ^run.id)
          |> select([s], %{app: s.app, status: s.status, error: s.error})
          |> Repo.all()

        Map.put(run, :sources, statuses)
    end
  end

  @doc """
  The sources of a run, rebuilt exactly as fetched:
  `%{app => {:ok, data} | {:error, reason}}`, ready for `Plan.build/3`.
  """
  def sources(%Run{id: id}) do
    # :safe refuses atoms the VM hasn't seen. In interactive (dev) code
    # loading, the modules that own the stored keys (e.g. Fetcher's
    # :limits) may not be loaded after a restart, so load all of them.
    {:ok, modules} = :application.get_key(:trading_portfolio, :modules)
    Enum.each(modules, &Code.ensure_loaded!/1)

    SourceSnapshot
    |> where(run_id: ^id)
    # Only the term is decoded; skip the jsonb payload.
    |> select([s], struct(s, [:app, :status, :error, :term]))
    |> Repo.all()
    |> Map.new(fn s ->
      app = String.to_existing_atom(s.app)

      case s do
        %{status: "ok", term: term} when is_binary(term) ->
          {app, {:ok, :erlang.binary_to_term(term, [:safe])}}

        %{error: error} ->
          {app, {:error, error}}
      end
    end)
  end

  @doc "The latest run of `kind` taken during New York `session_date`, or nil."
  def latest_for_session(%Date{} = session_date, kind) do
    {from, to} = ny_day(session_date)

    Run
    |> where([r], r.kind == ^kind and r.taken_at >= ^from and r.taken_at < ^to)
    |> order_by(desc: :taken_at)
    |> limit(1)
    |> Repo.one()
  end

  @doc """
  The latest run taken before `run`'s New York session date: the baseline
  for "changes since yesterday". Any kind.
  """
  def previous_session_run(%Run{taken_at: taken_at}) do
    {from, _} = taken_at |> ny_date() |> ny_day()
    Run |> where([r], r.taken_at < ^from) |> order_by(desc: :taken_at) |> limit(1) |> Repo.one()
  end

  defp ny_date(dt), do: dt |> DateTime.shift_zone!("America/New_York") |> DateTime.to_date()

  defp ny_day(date) do
    start = fn d ->
      d |> DateTime.new!(~T[00:00:00], "America/New_York") |> DateTime.shift_zone!("Etc/UTC")
    end

    {start.(date), start.(Date.add(date, 1))}
  end

  @doc "A time as the database stores it: UTC, microsecond precision, whatever the caller's zone."
  def stored_time(%DateTime{} = dt) do
    %{microsecond: {us, _}} = utc = DateTime.shift_zone!(dt, "Etc/UTC")
    %{utc | microsecond: {us, 6}}
  end

  @doc "The latest run, or nil."
  def latest, do: Run |> order_by(desc: :taken_at) |> limit(1) |> Repo.one()

  # jsonb wants string-keyed maps; round-trip through Jason to get one.
  defp encodable(data), do: data |> Jason.encode!() |> Jason.decode!() |> wrap()
  defp wrap(m) when is_map(m), do: m
  defp wrap(other), do: %{"value" => other}

  defp to_string_error(r) when is_binary(r), do: r
  defp to_string_error(r), do: inspect(r)
end
