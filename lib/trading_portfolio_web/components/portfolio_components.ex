defmodule TradingPortfolioWeb.PortfolioComponents do
  @moduledoc """
  The plan page's building blocks. Badge classes are DESIGN.md's fixed
  table (evidence levels and suggestions); nothing here inlines a colour.
  """
  use Phoenix.Component

  import TradingPortfolioWeb.CoreComponents, only: [icon: 1]

  @badge "inline-block px-1.5 py-0.5 border text-[11px] uppercase tracking-wide whitespace-nowrap"

  @level_classes %{
    strong: "border-success/40 text-success bg-success/10",
    leaning: "border-info/40 text-info bg-info/10",
    thin: "border-base-content/20 text-base-content/50",
    negative: "border-error/40 text-error bg-error/10"
  }

  @doc "An evidence level. Leaning offered for capital carries a muted `exploratory` suffix."
  attr :level, :atom, required: true
  attr :exploratory, :boolean, default: false

  def level_badge(assigns) do
    assigns = assign(assigns, :cls, [@badge, Map.get(@level_classes, assigns.level, "")])

    ~H"""
    <span class="inline-flex items-center gap-1">
      <span class={@cls}>{@level}</span>
      <span
        :if={@exploratory and @level == :leaning}
        class="font-data text-[10px] text-base-content/40"
      >
        exploratory
      </span>
    </span>
    """
  end

  @doc """
  What the evidence levels and the fragile flag mean, with the thresholds
  read from `Rules`, plus what each level suggests for running and paper
  strategies.
  """
  def level_legend(assigns) do
    assigns =
      assign(assigns,
        closes: TradingPortfolio.Rules.get(:min_closes),
        sessions: TradingPortfolio.Rules.get(:min_sessions),
        drop: TradingPortfolio.Rules.get(:fragility_drop_best)
      )

    ~H"""
    <div id="level-legend" class="mt-3 border-t border-base-300 pt-2 text-[11px] text-base-content/60">
      <h3 class="uppercase tracking-wide text-base-content/50 mb-1">What the tags mean</h3>
      <dl class="grid grid-cols-[auto_1fr] gap-x-3 gap-y-1">
        <dt><.level_badge level={:strong} /></dt>
        <dd>
          Full sample ({@closes}+ closes, {@sessions}+ sessions in this regime) and the
          lower 95% bound, adjusted for testing several regimes, is above 0. The
          strongest evidence. Running: keep. Paper: candidate.
        </dd>
        <dt><.level_badge level={:leaning} /></dt>
        <dd>
          Full sample and the blended mean is above 0, but the lower bound is not.
          Probably positive, not proven. Running: keep. Paper: watch. Marked
          <span class="font-data text-base-content/40">exploratory</span>
          where it is offered for capital.
        </dd>
        <dt><.level_badge level={:thin} /></dt>
        <dd>
          Too few closes or sessions to judge, or capped: paper and live disagree on
          sign, or the evidence uses backfilled regime labels. No suggestion.
        </dd>
        <dt><.level_badge level={:negative} /></dt>
        <dd>
          Full sample and the blended mean is 0 or below. Running: consider pausing.
          Paper: no suggestion.
        </dd>
        <dt>
          <.tag color="warning">fragile</.tag>
        </dt>
        <dd>
          Turns negative without its best {@drop} sessions: a few big days carry it.
          Shown beside the level, never instead of it.
        </dd>
      </dl>
    </div>
    """
  end

  @doc "A suggestion. No suggestion renders as a muted dash, never an empty cell."
  attr :action, :atom, default: nil

  def action_badge(%{action: nil} = assigns) do
    ~H"""
    <span class="font-data text-base-content/30" title="no suggestion">—</span>
    """
  end

  def action_badge(assigns) do
    cls =
      case assigns.action do
        :keep -> "border-success/40 text-success bg-success/10"
        :consider_pausing -> "border-error/40 text-error bg-error/10"
        :candidate -> "border-success/60 text-success"
        :watch -> "border-info/60 text-info"
      end

    assigns = assign(assigns, cls: [@badge, cls], text: action_text(assigns.action))

    ~H"""
    <span class={@cls}>{@text}</span>
    """
  end

  def action_text(:consider_pausing), do: "consider pausing"
  def action_text(nil), do: "—"
  def action_text(a), do: to_string(a)

  @doc "A plain bordered badge in one theme colour."
  attr :color, :string, default: "base-content"
  attr :title, :string, default: nil
  slot :inner_block, required: true

  def tag(assigns) do
    assigns =
      assign(assigns, :cls, [
        @badge,
        case assigns.color do
          "warning" -> "border-warning/40 text-warning bg-warning/10"
          "error" -> "border-error/40 text-error bg-error/10"
          "info" -> "border-info/40 text-info"
          "primary" -> "border-primary/40 text-primary"
          _ -> "border-base-content/20 text-base-content/60"
        end
      ])

    ~H"""
    <span class={@cls} title={@title}>{render_slot(@inner_block)}</span>
    """
  end

  @doc "Strategy name, source app and full version_id (selectable, never truncated)."
  attr :name, :string, default: nil
  attr :app, :any, required: true
  attr :version_id, :string, required: true
  attr :mode, :atom, default: nil

  def strategy(assigns) do
    ~H"""
    <div class="min-w-0">
      <div class="text-sm normal-case tracking-normal">{@name || "(unnamed)"}</div>
      <div class="flex flex-wrap items-center gap-x-2 gap-y-0.5 text-[11px]">
        <span class="font-data text-primary/80">{@app}</span>
        <span :if={@mode} class="font-data text-base-content/50">{@mode}</span>
        <span class="font-data text-base-content/60 select-all break-all">{@version_id}</span>
        <.copy_id value={@version_id} />
      </div>
    </div>
    """
  end

  @doc """
  A copy button for a version_id: Heroicons' `document-duplicate`, which
  turns into a `check` for a moment once copied. It only copies to the
  clipboard: the click is handled in `assets/js/app.js` from `data-copy`,
  so the id is never interpolated into script, and nothing is sent to the
  server or to another app (promote in trading_system itself).
  """
  attr :value, :string, required: true

  def copy_id(assigns) do
    ~H"""
    <button
      type="button"
      data-copy={@value}
      aria-label={"Copy version ID #{@value}"}
      title="Copy version ID"
      class="inline-flex items-center p-0.5 border border-transparent text-base-content/50 hover:text-primary hover:border-primary/40"
    >
      <span class="hero-document-duplicate h-3.5 w-3.5" data-copy-idle></span>
      <span class="hero-check h-3.5 w-3.5 text-success hidden" data-copy-done></span>
    </button>
    """
  end

  @doc "A section: bordered panel with an uppercase header."
  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :icon, :string, required: true
  slot :aside
  slot :inner_block, required: true

  def panel(assigns) do
    ~H"""
    <section id={@id} class="border border-base-300 bg-base-200">
      <header class="flex flex-wrap items-center gap-2 px-4 py-2 bg-base-300 border-b border-base-300">
        <.icon name={@icon} class="h-4 w-4 text-primary" />
        <h2 class="text-sm uppercase tracking-wider">{@title}</h2>
        <div class="ml-auto flex flex-wrap items-center gap-2">{render_slot(@aside)}</div>
      </header>
      <div class="p-4 space-y-4">{render_slot(@inner_block)}</div>
    </section>
    """
  end

  @doc "A full-width strip: error for a missing or stale source, warning for a caveat."
  attr :kind, :atom, values: [:error, :warning, :info], required: true
  attr :id, :string, default: nil
  slot :inner_block, required: true

  def strip(assigns) do
    assigns =
      assign(assigns, :cls, [
        "flex items-start gap-2 px-3 py-2 border font-data text-xs",
        case assigns.kind do
          :error -> "border-error/50 bg-error/10 text-error"
          :warning -> "border-warning/40 bg-warning/10 text-warning"
          :info -> "border-info/40 bg-info/10 text-info"
        end
      ])

    ~H"""
    <div id={@id} class={@cls}>
      <.icon
        name={if @kind == :info, do: "hero-information-circle", else: "hero-exclamation-triangle"}
        class="h-4 w-4 shrink-0 mt-px"
      />
      <div>{render_slot(@inner_block)}</div>
    </div>
    """
  end

  @doc "An empty state that states the answer."
  attr :heading, :string, required: true
  attr :icon, :string, default: "hero-check-circle"
  slot :inner_block

  def answer(assigns) do
    ~H"""
    <div class="flex flex-col items-center gap-1 py-6 text-center">
      <.icon name={@icon} class="h-8 w-8 text-primary/30" />
      <div class="text-sm uppercase tracking-wider">{@heading}</div>
      <div class="font-data text-xs text-base-content/50 max-w-xl">{render_slot(@inner_block)}</div>
    </div>
    """
  end

  @doc """
  A two-or-more state segmented control (hard edges, active in primary).
  The click sends `%{"choice" => value}`: never `phx-value-value`, which a
  button's own (empty) `value` overwrites in the browser.
  """
  attr :event, :string, required: true
  attr :value, :any, required: true
  attr :options, :list, required: true, doc: "[{value, label}]"
  attr :id, :string, required: true

  def segmented(assigns) do
    ~H"""
    <div id={@id} class="inline-flex border border-base-content/20 font-data text-[11px]">
      <button
        :for={{v, label} <- @options}
        type="button"
        phx-click={@event}
        phx-value-choice={v}
        class={[
          "px-2 py-0.5 uppercase tracking-wide border-r last:border-r-0 border-base-content/20",
          if(to_string(v) == to_string(@value),
            do: "bg-primary/15 text-primary",
            else: "text-base-content/60 hover:text-primary"
          )
        ]}
      >
        {label}
      </button>
    </div>
    """
  end

  @doc """
  A return figure coloured by sign: `success` above zero, `error` below,
  muted at zero or with no value. Gain and loss only, never trade
  direction (that is `--color-long` / `--color-short`). `force` overrides
  the sign, e.g. `"error"` for a DIVERGING row's live figures.
  """
  attr :value, :any, required: true
  attr :format, :atom, values: [:r, :usd2], default: :r
  attr :force, :string, default: nil

  def signed(assigns) do
    assigns =
      assign(assigns,
        text: if(assigns.format == :usd2, do: usd2(assigns.value), else: r(assigns.value)),
        cls: sign_class(assigns.force, assigns.value)
      )

    ~H"""
    <span class={["font-data", @cls]}>{@text}</span>
    """
  end

  defp sign_class("error", _), do: "text-error"
  defp sign_class(_, v) when is_number(v) and v > 0, do: "text-success"
  defp sign_class(_, v) when is_number(v) and v < 0, do: "text-error"
  defp sign_class(_, _), do: "text-base-content/50"

  # --- formatting ------------------------------------------------------

  @doc "Whole US dollars with thousands separators: $12,000."
  def usd(nil), do: "—"
  def usd(x) when is_number(x), do: sign(x) <> "$" <> commas(abs(round(x)))

  @doc "US dollars to the cent: $8.12."
  def usd2(nil), do: "—"

  def usd2(x) when is_number(x) do
    cents = round(abs(x) * 100)
    sign(x) <> "$" <> commas(div(cents, 100)) <> "." <> pad2(rem(cents, 100))
  end

  @doc "An R value to 3 places."
  def r(nil), do: "—"
  def r(x) when is_number(x), do: :erlang.float_to_binary(x * 1.0, decimals: 3)

  @doc "A fraction as a percent: 0.003 -> 0.3%."
  def pct(nil), do: "—"
  def pct(x) when is_number(x), do: trim(:erlang.float_to_binary(x * 100.0, decimals: 3)) <> "%"

  @doc "An R unit in words. R is never compared across apps."
  def unit(:stop_distance), do: "stop distance"
  def unit(:premium_at_risk), do: "premium at risk"
  def unit(:stop_pct_of_gross), do: "stop % of gross"
  def unit(nil), do: "unit unknown"
  def unit(u), do: u |> to_string() |> String.replace("_", " ")

  def ny_time(nil), do: "—"

  def ny_time(%DateTime{} = dt),
    do: dt |> DateTime.shift_zone!("America/New_York") |> Calendar.strftime("%Y-%m-%d %H:%M ET")

  defp sign(x) when x < 0, do: "-"
  defp sign(_), do: ""

  defp commas(n) do
    n
    |> Integer.to_string()
    |> String.reverse()
    |> String.replace(~r/(\d{3})(?=\d)/, "\\1,")
    |> String.reverse()
  end

  defp pad2(n), do: n |> Integer.to_string() |> String.pad_leading(2, "0")

  defp trim(s), do: s |> String.trim_trailing("0") |> String.trim_trailing(".")
end
