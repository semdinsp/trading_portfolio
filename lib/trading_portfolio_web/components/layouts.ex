defmodule TradingPortfolioWeb.Layouts do
  @moduledoc """
  Layouts for the "Dark Pool" terminal theme shared by every app in the
  workspace (see `DESIGN.md`). Copied from `trading_signal`'s layouts;
  the only app-specific piece is the navbar's permanent
  `advisory · read-only` chip, which stands where siblings show a hub
  connection indicator: this app never connects to the hub, and the one
  fact an operator must never be unsure of here is that nothing on the
  page can change a live system.
  """
  use TradingPortfolioWeb, :html

  embed_templates "layouts/*"

  @doc """
  Standard page layout: navbar, a centred content column, flash group.
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"

  attr :current_scope, :map,
    default: nil,
    doc: "the current [scope](https://phoenix.hexdocs.pm/scopes.html)"

  slot :inner_block, required: true

  def app(assigns) do
    ~H"""
    <.trading_navbar />

    <main class="px-4 py-8 sm:px-6 lg:px-8">
      <div class="mx-auto max-w-7xl">
        {render_slot(@inner_block)}
      </div>
    </main>

    <.flash_group flash={@flash} />
    """
  end

  @doc """
  Shows the flash group with standard titles and content.
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:error}
        title={gettext("We can't find the internet")}
        phx-disconnected={show(".phx-client-error #client-error") |> JS.remove_attribute("hidden")}
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title={gettext("Something went wrong!")}
        phx-disconnected={show(".phx-server-error #server-error") |> JS.remove_attribute("hidden")}
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>
    </div>
    """
  end

  @nav [
    {"/", "hero-clipboard-document-check", "Plan"},
    {"/performance", "hero-chart-bar", "Performance"},
    {"/rules", "hero-scale", "Rules"},
    {"/settings", "hero-cog-6-tooth", "Settings"}
  ]

  @doc """
  The only navbar. Same shape as every sibling's `trading_navbar/1`.
  """
  def trading_navbar(assigns) do
    assigns = assign(assigns, :nav, @nav)

    ~H"""
    <header class="navbar bg-base-300 border-b border-primary/20 px-4 sm:px-6 lg:px-8 min-h-14 h-14">
      <div class="navbar-start">
        <a href="/" class="flex items-center gap-2 px-2">
          <span class="w-2 h-2 bg-primary shrink-0"></span>
          <span class="text-lg font-bold uppercase tracking-[0.08em] text-base-content">
            Trading<span class="text-primary">://</span>Portfolio
          </span>
        </a>
      </div>

      <div class="navbar-center hidden lg:flex">
        <ul class="menu menu-horizontal px-1 gap-1 font-data text-xs uppercase tracking-wider">
          <li :for={{href, icon, label} <- @nav}>
            <a
              href={href}
              class="rounded-none border border-transparent hover:border-primary/40 hover:bg-primary/10 hover:text-primary"
            >
              <.icon name={icon} class="h-4 w-4 mr-1" /> {label}
            </a>
          </li>
        </ul>
      </div>

      <div class="navbar-end">
        <span
          id="advisory-chip"
          class="px-1.5 py-0.5 border border-info/40 text-info bg-info/10 font-data text-[11px] uppercase tracking-wide"
          title="This app never places orders or writes to another app"
        >
          Advisory · read-only
        </span>
      </div>
    </header>
    """
  end
end
