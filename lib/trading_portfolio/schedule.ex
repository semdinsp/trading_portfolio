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
  - `intraday/1` (every 15 minutes, 09:45 to the close): snapshot every
    source, so today's figures move during the day. Stores no plan and
    sends no alert.
  - `post_close/1` (16:15): snapshot every source again, then measure and
    store the result of every earlier session's stored plan
    (`TradingPortfolio.TrackRecord`).
  - `check_now/1` (the page's button, any time): snapshot every source.
  - A `switched` check also sends an alert.

  Nothing here writes to another app: the only calls out are the
  allowlisted reads in `TradingPortfolio.Sources.Fetcher`.

  Every function takes `opts` so tests can inject `:now` and the fetchers.
  """

  require Logger

  alias TradingPortfolio.{Alerts, RegimeChecks, Snapshots, TrackRecord}
  alias TradingPortfolio.Sources.Fetcher
  alias TradingCore.MarketHours

  @tz TradingPortfolio.Market.tz()
  @open TradingPortfolio.Market.open()
  @close ~T[16:00:00]
  @pre_open_at ~T[08:45:00]
  @first_intraday ~T[09:45:00]
  @intraday_minutes 15
  @post_close_at ~T[16:15:00]
  @confirm_deadline ~T[09:45:00]
  @topic "portfolio:updates"

  @doc "Subscribe the caller to `{:portfolio_updated, what}` messages."
  def subscribe, do: Phoenix.PubSub.subscribe(TradingPortfolio.PubSub, @topic)

  def broadcast(what),
    do: Phoenix.PubSub.broadcast(TradingPortfolio.PubSub, @topic, {:portfolio_updated, what})

  defdelegate ny(now), to: TradingPortfolio.Market
  defdelegate session_date(now), to: TradingPortfolio.Market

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

  @doc """
  Every 15 minutes while the market is open: snapshot every source. Skips
  a run at or before the open or after the close (13:00 on early-close
  days); the one at the close itself counts.
  """
  def intraday(opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    if market_hours?(now), do: snapshot("intraday", opts), else: {:skip, :outside_market_hours}
  end

  @doc "After the open, up to and including the close (early closes too)."
  # To the minute: cron starts the 16:00 run a moment after 16:00:00.
  def market_hours?(now) do
    local = ny(now)
    time = %{DateTime.to_time(local) | second: 0, microsecond: {0, 0}}

    Time.compare(time, @open) == :gt and
      Time.compare(time, close(DateTime.to_date(local))) != :gt
  end

  defp close(date) do
    case MarketHours.early_close("US_EQUITIES", date) do
      {time, @tz} -> time
      nil -> @close
    end
  end

  @doc "On request, any day: snapshot every source."
  def check_now(opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    fetch_all = Keyword.get(opts, :fetch_all, &Fetcher.fetch_all/0)
    record(fetch_all, "manual", now)
  end

  @doc """
  Queue `check_now/1`. `:started`, `:running` when one is already on its
  way, or `:too_soon` when one finished within the worker's period.
  """
  def request_check do
    case Oban.insert(TradingPortfolio.Workers.CheckNow.new(%{})) do
      {:ok, %{conflict?: true, state: "completed"}} -> :too_soon
      {:ok, %{conflict?: true}} -> :running
      {:ok, _job} -> :started
    end
  end

  @doc "When the next scheduled snapshot after `now` is due (the crontab's times)."
  def next_snapshot(%DateTime{} = now) do
    today = session_date(now)

    0..10
    |> Stream.map(&Date.add(today, &1))
    |> Stream.filter(&trading_day?/1)
    |> Stream.flat_map(&snapshot_times/1)
    |> Enum.find(&(DateTime.compare(&1, now) == :gt))
  end

  defp snapshot_times(date) do
    intraday =
      @first_intraday
      |> Stream.iterate(&Time.add(&1, @intraday_minutes, :minute))
      |> Enum.take_while(&(Time.compare(&1, close(date)) != :gt))

    for t <- [@pre_open_at] ++ intraday ++ [@post_close_at], do: DateTime.new!(date, t, @tz)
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
      record(fetch_all, kind, now)
    else
      {:skip, :not_a_trading_day}
    end
  end

  defp record(fetch_all, kind, now) do
    {:ok, run} = Snapshots.record(fetch_all.(), kind, now: now)
    broadcast({:snapshot, run.id})
    {:ok, run}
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
