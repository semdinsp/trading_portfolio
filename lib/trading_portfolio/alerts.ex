defmodule TradingPortfolio.Alerts do
  @moduledoc """
  Phone alerts through the `:notifier` library (semdinsp/elixir-notifier),
  Telegram only (`:info`), delivered by this app's Oban
  (`notifications` queue, with retries).

  - **Morning** (after the 08:45 plan is stored): today's plan, the
    capital set at Now, and the track record's verdict.
  - **Switched** (09:31-09:45): trading_signal's label after the open
    differs from the morning label.

  Sending never raises: a failure is logged, never passed to the caller,
  so an alert problem can't stop a snapshot. Off with
  `config :trading_portfolio, :alerts_enabled, false` (test).
  Credentials come from `TELEGRAM_BOT_TOKEN` / `TELEGRAM_CHAT_ID`
  (`config/runtime.exs`); without them the send is skipped with a warning.
  Text is advisory: nothing here asks another app to act.
  """

  require Logger

  @prefix "trading_portfolio: "

  def enabled?, do: Application.get_env(:trading_portfolio, :alerts_enabled, true)

  @doc "Send the morning alert for a stored plan. Always `:ok`."
  def morning(stored, summary, opts \\ []) do
    {title, body} = morning_text(stored, summary)
    notify(title, body, opts)
  end

  @doc "Send the label-switched alert for a regime check. Always `:ok`."
  def switched(check, opts \\ []) do
    {title, body} = switched_text(check)
    notify(title, body, opts)
  end

  @doc "Title and body of the morning alert. Pure."
  def morning_text(stored, summary) do
    plan = stored.plan
    now = Enum.find(stored.capitals, %{}, &(&1["kind"] == "now"))
    live = plan["live_now"]

    keep = live && Enum.count(live, &(&1["action"] == "keep"))
    pause = live && Enum.filter(live, &(&1["action"] == "consider_pausing"))
    # Strong only (action "candidate"), the same set the track record and
    # the capital engine count; Leaning rows are "watch".
    paper = Enum.count(plan["paper_candidates"] || [], &(&1["action"] == "candidate"))

    running =
      if live,
        do:
          "Running in trading_live: #{keep} keep, #{length(pause)} consider pausing." <>
            Enum.map_join(
              pause,
              "",
              &"\n  pause? #{&1["name"]} (trading_live #{&1["version_id"]})"
            ),
        else: "trading_live is down: running strategies unknown."

    set =
      case now do
        %{"error" => e} when is_binary(e) ->
          "No capital view: #{e}."

        %{"set" => []} ->
          "Nothing fits at Now (#{money(now["capital"])}): all capital idle."

        %{"set" => set} ->
          "At Now (#{money(now["capital"])}), #{length(set)} fit together, " <>
            "#{money(now["expected_usd_per_session"])}/session expected:" <>
            Enum.map_join(set, "", fn s ->
              "\n  #{s["name"]} x#{s["units"]} (#{s["app"]} #{s["version_id"]})"
            end)

        _ ->
          "No capital view."
      end

    record =
      case summary.status do
        :beats_all ->
          "Track record: ahead of all three over #{summary.sessions} sessions."

        :unproven ->
          "Track record: unproven (" <> Enum.join(summary.reasons, "; ") <> ")."
      end

    body =
      Enum.join(
        [
          "Label #{stored.regime_label} (last known; confirmed after 09:30).",
          running,
          set,
          "Paper candidates (Strong): #{paper}.",
          record,
          "Simulated from past results."
        ],
        "\n"
      )

    {"plan for #{Calendar.strftime(stored.session_date, "%a %d %b")} (#{stored.regime_label})",
     body}
  end

  @doc "Send the no-plan-today alert. Always `:ok`."
  def no_plan(session_date, reason, opts \\ []) do
    {title, body} = no_plan_text(session_date, reason)
    notify(title, body, opts)
  end

  @doc "Title and body of the no-plan alert. Pure."
  def no_plan_text(session_date, reason) do
    why =
      case reason do
        :no_regime_label -> "trading_signal gave no regime label at 08:45"
        :after_open -> "the snapshot was taken after the open"
        other -> inspect(other)
      end

    {"no plan stored for #{Calendar.strftime(session_date, "%a %d %b")}",
     "No plan was stored today: #{why}. Today won't count in the track record."}
  end

  @doc "Title and body of the switched alert. Pure."
  def switched_text(check) do
    {"label switched to #{check.label}",
     "trading_signal's label after the open is #{check.label}, not #{check.morning_label}. " <>
       "The page now shows the #{check.label} plan. The morning plan stays the one judged " <>
       "in the track record."}
  end

  defp money(nil), do: "$?"
  defp money(x), do: "$" <> (x |> round() |> Integer.to_string() |> group())

  defp group(s),
    do: s |> String.reverse() |> String.replace(~r/(\d{3})(?=\d)/, "\\1,") |> String.reverse()

  defp notify(title, body, opts) do
    if enabled?() do
      send = Keyword.get(opts, :send, &Notifier.notify/4)

      try do
        case send.(:info, @prefix <> title, body, url: url()) do
          {:ok, _} -> :ok
          {:error, reason} -> Logger.warning("[Alerts] #{title} not sent: #{inspect(reason)}")
        end
      rescue
        e -> Logger.warning("[Alerts] #{title} not sent: #{Exception.message(e)}")
      catch
        kind, reason -> Logger.warning("[Alerts] #{title} not sent: #{inspect({kind, reason})}")
      end
    end

    :ok
  end

  defp url do
    TradingPortfolioWeb.Endpoint.url()
  rescue
    _ -> nil
  end
end
