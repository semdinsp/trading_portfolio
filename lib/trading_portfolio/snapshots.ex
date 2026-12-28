defmodule TradingPortfolio.Snapshots do
  @moduledoc """
  Append-only record of every source read. One `snapshot_runs` row per
  fetch, one `source_snapshots` row per source (status, error, and the
  normalised data as a compressed Erlang term).
  There is no update function, and a database trigger refuses UPDATE on
  both tables: old data is never rewritten, and a failed source is stored
  as failed, never filled from an earlier run.
  """

  import Ecto.Query

  # Evidence takes in the session's trades from the post-close run on.
  @evidence_updates_at ~T[16:15:00]

  alias TradingPortfolio.{Market, Plan, Repo}
  alias TradingPortfolio.Rules
  alias TradingPortfolio.Snapshots.{Run, SourceSnapshot}

  @doc """
  Store one fetch. `sources` is `Fetcher.fetch_all/0`'s result; `kind` is
  e.g. `"pre_open"`, `"intraday"`, `"post_close"` or `"manual"`.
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
        # Only the term is stored, compressed (binary_to_term reads it as
        # is). The jsonb `payload` copy stopped on 2026-12-23: nothing read
        # it and it doubled each run's size; older rows keep theirs.
        {status, error, term} =
          case result do
            {:ok, data} -> {"ok", nil, :erlang.term_to_binary(data, [:compressed])}
            {:error, reason} -> {"down", to_string_error(reason), nil}
          end

        Repo.insert!(%SourceSnapshot{
          run_id: run.id,
          app: Atom.to_string(app),
          status: status,
          error: error,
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
    {from, to} = Market.day_bounds(session_date)

    Run
    |> where([r], r.kind == ^kind and r.taken_at >= ^from and r.taken_at < ^to)
    |> order_by(desc: :taken_at)
    |> limit(1)
    |> Repo.one()
  end

  @doc """
  The pre-open run of `run`'s session, or nil: what the plan was before any
  of the day's trades. One taken after the open doesn't count.
  """
  def morning_run(%Run{taken_at: at}) do
    morning = at |> Market.session_date() |> latest_for_session("pre_open")
    if morning && before_open?(morning), do: morning
  end

  @doc "True for a run taken before 09:30 New York time."
  def before_open?(%Run{taken_at: at}), do: Time.compare(ny_time(at), Market.open()) == :lt

  @doc """
  The sources to build `run`'s plan from: `sources/1`, but for a run taken
  during the session the evidence is held at the pre-open run's
  (`Plan.hold_evidence/3`). `load` reads one run's sources.
  """
  def plan_sources(%Run{} = run, load \\ &sources/1) do
    if during_session?(run) do
      morning = morning_run(run)
      held = if morning, do: load.(morning), else: %{}
      Plan.hold_evidence(load.(run), held, Market.session_date(run.taken_at))
    else
      load.(run)
    end
  end

  defp during_session?(%Run{kind: "post_close"}), do: false

  defp during_session?(run),
    do:
      not before_open?(run) and
        Time.compare(ny_time(run.taken_at), @evidence_updates_at) == :lt

  defp ny_time(at), do: at |> Market.ny() |> DateTime.to_time()

  @doc """
  The latest run taken before `run`'s New York session date: the baseline
  for "changes since yesterday". Any kind.
  """
  def previous_session_run(%Run{taken_at: taken_at}) do
    {from, _} = taken_at |> Market.session_date() |> Market.day_bounds()
    Run |> where([r], r.taken_at < ^from) |> order_by(desc: :taken_at) |> limit(1) |> Repo.one()
  end

  @doc "A time as the database stores it: UTC, microsecond precision, whatever the caller's zone."
  def stored_time(%DateTime{} = dt) do
    %{microsecond: {us, _}} = utc = DateTime.shift_zone!(dt, "Etc/UTC")
    %{utc | microsecond: {us, 6}}
  end

  @doc "Hours after which the latest snapshot is called stale (page and MCP)."
  def stale_hours, do: 24

  @doc "The latest run, or nil."
  def latest, do: Run |> order_by(desc: :taken_at) |> limit(1) |> Repo.one()

  defp to_string_error(r) when is_binary(r), do: r
  defp to_string_error(r), do: inspect(r)
end
