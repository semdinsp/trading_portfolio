defmodule TradingPortfolio.Schedule do
  @moduledoc """
  The daily schedule, America/New_York, US-equities trading days only.
  Oban cron calls these (see `config/config.exs`); each is also safe to call
  by hand.

  - `pre_open/1` (08:45): snapshot every source. The page builds the plan
    for the last known label plus an alternative for every other label
    from that snapshot.
  - `confirm/1` (each minute 09:31-09:45): once trading_signal has
    evaluated a label in today's session, record `confirmed` or `switched`
    (the matching alternative becomes the plan). At 09:45 with no label,
    record `unconfirmed`.
    After the snapshot, the plan for the morning label is stored for the
    track record and the morning alert is sent.
  - `post_close/1` (16:15): snapshot every source again, then measure and
    store the result of every earlier session's stored plan
    (`TradingPortfolio.TrackRecord`).
  - A `switched` check also sends an alert.

  Nothing here writes to another app: the only calls out are the
  allowlisted reads in `TradingPortfolio.Sources.Fetcher`.

  Every function takes `opts` so tests can inject `:now` and the fetchers.
  """

  require Logger

  alias TradingPortfolio.{Alerts, RegimeChecks, Snapshots, TrackRecord}
  alias TradingPortfolio.Sources.Fetcher
  alias TradingCore.MarketHours

  @tz "America/New_York"
  @open ~T[09:30:00]
  @confirm_deadline ~T[09:45:00]
  @topic "portfolio:updates"

  @doc "Subscribe the caller to `{:portfolio_updated, what}` messages."
  def subscribe, do: Phoenix.PubSub.subscribe(TradingPortfolio.PubSub, @topic)

  def broadcast(what),
    do: Phoenix.PubSub.broadcast(TradingPortfolio.PubSub, @topic, {:portfolio_updated, what})

  @doc "`now` in New York."
  def ny(%DateTime{} = now), do: DateTime.shift_zone!(now, @tz)

  @doc "The US-equities session date of `now`."
  def session_date(%DateTime{} = now), do: now |> ny() |> DateTime.to_date()

  @doc "Weekday and not an NYSE holiday."
  def trading_day?(%Date{} = d),
    do: Date.day_of_week(d) in 1..5 and not MarketHours.holiday?("US_EQUITIES", d)

  @doc "08:45: snapshot every source, store today's plan, send the morning alert."
  def pre_open(opts \\ []) do
    with {:ok, run} <- snapshot("pre_open", opts) do
      safely("store today's plan", fn ->
        now = Keyword.get(opts, :now, DateTime.utc_now())

        case TrackRecord.store_plan(run, Snapshots.sources(run), now: now) do
          {:ok, stored} ->
            broadcast({:plan_stored, stored.session_date})
            Alerts.morning(stored, TrackRecord.summary(TrackRecord.results()), opts)

          {:skip, reason} = other ->
            Logger.warning("[Schedule] no plan stored for #{run.id}: #{inspect(other)}")
            Alerts.no_plan(session_date(run.taken_at), reason, opts)

          other ->
            Logger.warning("[Schedule] no plan stored for #{run.id}: #{inspect(other)}")
        end
      end)

      {:ok, run}
    end
  end

  @doc "16:15: snapshot every source again, then measure earlier sessions' plans."
  def post_close(opts \\ []) do
    with {:ok, run} <- snapshot("post_close", opts) do
      safely("measure stored plans", fn ->
        now = Keyword.get(opts, :now, DateTime.utc_now())

        stored =
          TrackRecord.finalize_due(run, Snapshots.sources(run), session_date(now), now: now)

        if stored != [], do: broadcast({:results_stored, length(stored)})
      end)

      {:ok, run}
    end
  end

  # The snapshot is already stored: a track-record or alert failure is
  # logged and must not fail the job (a retry would snapshot again).
  defp safely(what, fun) do
    fun.()
  rescue
    e ->
      Logger.error("[Schedule] #{what} failed: " <> Exception.format(:error, e, __STACKTRACE__))
  end

  defp snapshot(kind, opts) do
    now = Keyword.get(opts, :now, DateTime.utc_now())

    if trading_day?(session_date(now)) do
      fetch_all = Keyword.get(opts, :fetch_all, &Fetcher.fetch_all/0)
      {:ok, run} = Snapshots.record(fetch_all.(), kind, now: now)
      broadcast({:snapshot, run.id})
      {:ok, run}
    else
      {:skip, :not_a_trading_day}
    end
  end

  @doc """
  After the open: confirm or switch the morning label, or give up at 09:45.
  Returns `{:ok, check}`, `:waiting`, or `{:skip, reason}`.
  """
  def confirm(opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    today = session_date(now)

    cond do
      not trading_day?(today) ->
        {:skip, :not_a_trading_day}

      RegimeChecks.for_date(today) ->
        {:skip, :already_decided}

      true ->
        morning = Snapshots.latest_for_session(today, "pre_open")
        current = Keyword.get(opts, :current_regime, &Fetcher.current_regime/0).()

        case decide(morning && morning.regime_label, current, now) do
          :wait ->
            :waiting

          {status, label, evaluated_at} ->
            with {:ok, check} <-
                   RegimeChecks.record(%{
                     session_date: today,
                     status: status,
                     morning_label: morning && morning.regime_label,
                     label: label,
                     evaluated_at: evaluated_at,
                     checked_at: now,
                     run_id: morning && morning.id
                   }) do
              broadcast({:regime_check, status})

              if status == "switched",
                do: safely("switched alert", fn -> Alerts.switched(check, opts) end)

              {:ok, check}
            end
        end
    end
  end

  @doc """
  Pure decision for `confirm/1`. `current` is `Fetcher.current_regime/0`'s
  result. A label counts only if trading_signal evaluated it for today's
  session, after the open; the last-session fallback never confirms.
  """
  def decide(morning_label, current, %DateTime{} = now) do
    today = session_date(now)
    opened = DateTime.new!(today, @open, @tz)

    case current do
      {:ok, %{source: :current, session_date: ^today, label: label} = r}
      when is_binary(label) ->
        if is_nil(r[:evaluated_at]) or DateTime.compare(r.evaluated_at, opened) != :lt do
          {if(label == morning_label, do: "confirmed", else: "switched"), label, r[:evaluated_at]}
        else
          wait_or_give_up(morning_label, now)
        end

      _ ->
        wait_or_give_up(morning_label, now)
    end
  end

  defp wait_or_give_up(morning_label, now) do
    if Time.compare(DateTime.to_time(ny(now)), @confirm_deadline) == :lt,
      do: :wait,
      else: {"unconfirmed", morning_label, nil}
  end
end
