defmodule TradingPortfolioWeb.SettingsLive do
  @moduledoc """
  Settings: MCP access tokens. Same model as trading_live's Settings page:
  one labelled Bearer token per client, each revocable on its own, only
  the SHA-256 hash stored (`TradingPortfolio.ApiTokens.ApiToken`).

  A new token is copied to the clipboard and shown once. The raw token
  lives only in this LiveView's assigns: dismissing it, leaving the page
  or reloading drops it, and nothing can show it again.

  Tokens created here carry `mcp:read` only, the one scope that unlocks
  anything (every MCP tool is a read; there is no write scope).
  """
  use TradingPortfolioWeb, :live_view

  import TradingPortfolioWeb.PortfolioComponents, only: [panel: 1]

  alias TradingPortfolio.ApiTokens

  @expiry_options [{"90 days", "90"}, {"30 days", "30"}, {"365 days", "365"}, {"Never", ""}]

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: "Settings")
     |> assign(tokens: ApiTokens.list_active(), label: "", expiry: "90", new_token: nil)}
  end

  @impl true
  def handle_event("validate", params, socket) do
    {:noreply,
     assign(socket,
       label: Map.get(params, "label", ""),
       expiry: Map.get(params, "expiry", socket.assigns.expiry)
     )}
  end

  def handle_event("create", params, socket) do
    label = params |> Map.get("label", "") |> String.trim()
    expiry = Map.get(params, "expiry", "")

    if label == "" do
      {:noreply,
       put_flash(socket, :error, "Give the token a label so you can tell it apart later.")}
    else
      case ApiTokens.create(%{label: label, scopes: ["mcp:read"], expires_in_days: expiry}) do
        {:ok, raw, token} ->
          {:noreply,
           socket
           |> assign(
             tokens: ApiTokens.list_active(),
             label: "",
             new_token: %{raw: raw, label: token.label, expires_at: token.expires_at}
           )
           |> push_event("copy-token", %{token: raw})}

        {:error, _changeset} ->
          {:noreply,
           put_flash(socket, :error, "Could not create the token; check the label and expiry.")}
      end
    end
  end

  def handle_event("dismiss_token", _params, socket),
    do: {:noreply, assign(socket, new_token: nil)}

  def handle_event("revoke", %{"id" => id}, socket) do
    case Enum.find(socket.assigns.tokens, &(&1.id == id)) do
      nil ->
        {:noreply, socket}

      token ->
        {:ok, _} = ApiTokens.revoke(token)

        {:noreply,
         socket
         |> assign(tokens: ApiTokens.list_active())
         |> put_flash(:info, "Token \"#{token.label}\" revoked; requests using it now fail.")}
    end
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, expiry_options: @expiry_options)

    ~H"""
    <Layouts.app flash={@flash}>
      <div id="settings" phx-hook=".CopyToken" class="space-y-6 max-w-4xl">
        <.panel id="mcp-tokens-panel" title="MCP access tokens" icon="hero-key">
          <p class="font-data text-[11px] text-base-content/60">
            Every call to <code>/mcp</code>
            needs <code>Authorization: Bearer &lt;token&gt;</code>
            with the <code>mcp:read</code>
            scope; without one the server answers 401. Create one token per client
            (Claude Code, Claude Desktop, another agent) so you can revoke one without
            affecting the others. Only a hash is stored: a token is shown once, here, when
            it is created.
          </p>

          <div
            :if={@new_token}
            id="new-token"
            class="border border-success/50 bg-success/10 p-3 space-y-2"
          >
            <div class="flex flex-wrap items-center gap-2 font-data text-xs text-success">
              <.icon name="hero-check-circle" class="h-4 w-4" />
              Token "{@new_token.label}" created and copied to your clipboard.
              <span class="text-warning">
                Shown once: it is gone when you dismiss it or leave this page.
              </span>
            </div>
            <div class="flex items-center gap-2">
              <code
                id="new-token-value"
                class="flex-1 min-w-0 break-all font-data text-xs px-2 py-1.5 border border-base-300 bg-base-100 select-all"
              >
                {@new_token.raw}
              </code>
              <button
                type="button"
                id="new-token-copy"
                data-copy={@new_token.raw}
                aria-label="Copy token"
                title="Copy token"
                class="inline-flex items-center gap-1 px-2 py-1.5 border border-primary/50 text-primary bg-primary/10 hover:bg-primary/20 font-data text-xs uppercase"
              >
                <span class="hero-document-duplicate h-3.5 w-3.5" data-copy-idle></span>
                <span class="hero-check h-3.5 w-3.5 text-success hidden" data-copy-done></span> Copy
              </button>
            </div>
            <p class="font-data text-[11px] text-base-content/60">
              Claude Code:
              <code class="text-base-content/80">
                claude mcp add --transport http trading-portfolio http://localhost:4011/mcp --header "Authorization: Bearer &lt;token&gt;"
              </code>
            </p>
            <button
              type="button"
              phx-click="dismiss_token"
              class="px-2 py-1 border border-base-300 font-data text-xs uppercase hover:border-primary/40"
            >
              I've saved it, hide it
            </button>
          </div>

          <form
            id="create-token-form"
            phx-change="validate"
            phx-submit="create"
            class="flex flex-wrap items-end gap-3"
          >
            <div class="flex flex-col gap-1">
              <label
                for="token-label"
                class="font-data text-[11px] uppercase tracking-wider text-base-content/60"
              >
                Label
              </label>
              <input
                type="text"
                name="label"
                id="token-label"
                value={@label}
                placeholder="claude-code"
                autocomplete="off"
                class="input input-sm rounded-none font-data"
              />
            </div>
            <div class="flex flex-col gap-1">
              <label
                for="token-expiry"
                class="font-data text-[11px] uppercase tracking-wider text-base-content/60"
              >
                Expires
              </label>
              <select name="expiry" id="token-expiry" class="select select-sm rounded-none font-data">
                <option :for={{text, v} <- @expiry_options} value={v} selected={v == @expiry}>
                  {text}
                </option>
              </select>
            </div>
            <span class="font-data text-[11px] text-base-content/50 pb-1.5">scope: mcp:read</span>
            <button
              type="submit"
              id="create-token"
              disabled={String.trim(@label) == ""}
              class="px-3 py-1.5 border border-primary/50 text-primary bg-primary/10 hover:bg-primary/20 font-data text-xs uppercase disabled:opacity-40"
            >
              Generate token
            </button>
          </form>

          <div :if={@tokens == []} id="no-tokens" class="font-data text-xs text-base-content/50">
            No active tokens.
          </div>
          <div :if={@tokens != []} class="overflow-x-auto">
            <table class="w-full text-xs" id="tokens-table">
              <thead class="text-[11px] uppercase tracking-wide text-base-content/50">
                <tr class="border-b border-base-300">
                  <th class="text-left py-1 pr-3">Label</th>
                  <th class="text-left py-1 pr-3">Scopes</th>
                  <th class="text-left py-1 pr-3">Created</th>
                  <th class="text-left py-1 pr-3">Expires</th>
                  <th class="text-left py-1 pr-3">Last used</th>
                  <th></th>
                </tr>
              </thead>
              <tbody class="font-data">
                <tr
                  :for={t <- @tokens}
                  id={"token-#{t.id}"}
                  class="border-b border-base-300/60"
                >
                  <td class="py-1.5 pr-3">{t.label}</td>
                  <td class="py-1.5 pr-3">{Enum.join(t.scopes, ", ")}</td>
                  <td class="py-1.5 pr-3">{utc(t.inserted_at)}</td>
                  <td class="py-1.5 pr-3">{utc(t.expires_at) || "never"}</td>
                  <td class="py-1.5 pr-3">{utc(t.last_used_at) || "never"}</td>
                  <td class="py-1.5 text-right">
                    <button
                      type="button"
                      phx-click="revoke"
                      phx-value-id={t.id}
                      data-confirm={"Revoke \"#{t.label}\"? Requests using it will start failing immediately."}
                      aria-label={"Revoke #{t.label}"}
                      class="px-2 py-0.5 border border-error/40 text-error hover:bg-error/10 uppercase"
                    >
                      Revoke
                    </button>
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
        </.panel>
      </div>
      <script :type={Phoenix.LiveView.ColocatedHook} name=".CopyToken">
        export default {
          mounted() {
            this.handleEvent("copy-token", ({token}) => {
              navigator.clipboard.writeText(token).catch(() => {});
            });
          }
        }
      </script>
    </Layouts.app>
    """
  end

  defp utc(nil), do: nil
  defp utc(%DateTime{} = t), do: Calendar.strftime(t, "%Y-%m-%d %H:%M UTC")
end
