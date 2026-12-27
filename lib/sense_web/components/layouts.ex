defmodule SenseWeb.Layouts do
  use SenseWeb, :html

  embed_templates "layouts/*"

  attr :current_page, :atom, default: nil
  slot :inner_block, required: true

  def app(assigns) do
    ~H"""
    <header>
      <nav class="mx-auto flex max-w-6xl flex-wrap items-center gap-x-2.5 px-4 pt-3 sm:gap-x-6">
        <.nav_link to={~p"/"} current={@current_page == :dashboard}>Dashboard</.nav_link>
        <.nav_link to={~p"/transactions"} current={@current_page == :transactions}>Transactions</.nav_link>
        <.nav_link to={~p"/budgets"} current={@current_page == :budgets}>Budgets</.nav_link>
        <.nav_link to={~p"/spending"} current={@current_page == :spending}>Spending</.nav_link>
        <.nav_link to={~p"/income"} current={@current_page == :income}>Income</.nav_link>
        <.nav_link to={~p"/investments"} current={@current_page == :investments}>Investments</.nav_link>
        <.nav_link to={~p"/retirement"} current={@current_page == :retirement}>Retirement</.nav_link>
        <.nav_link to={~p"/accounts"} current={@current_page == :accounts}>Accounts</.nav_link>
        <div class="hidden flex-1 items-center gap-x-6 lg:flex">
          <.less_used_links current_page={@current_page} />
        </div>
        <details
          id="more-pages"
          phx-click-away={JS.remove_attribute("open")}
          phx-window-keydown={JS.remove_attribute("open")}
          phx-key="Escape"
          class="relative ml-auto lg:hidden"
        >
          <summary class={[
            "gap-1 py-1 before:order-1 before:rotate-0 hover:text-text",
            if(@current_page in [:rules, :import, :invite, :settings],
              do: "text-text",
              else: "text-muted"
            )
          ]}>
            More
          </summary>
          <div class="absolute top-full right-0 z-20 flex w-36 flex-col rounded-md border border-edge bg-raised px-3 py-1.5 shadow-lg shadow-black/30 *:py-1.5">
            <.less_used_links current_page={@current_page} />
          </div>
        </details>
      </nav>
    </header>
    <main class="mx-auto max-w-6xl px-4 py-5">{render_slot(@inner_block)}</main>
    <p
      id="connection-lost"
      role="status"
      hidden
      phx-disconnected={JS.show()}
      phx-connected={JS.hide()}
      class="fixed right-4 bottom-4 rounded-md border border-edge bg-raised px-3 py-1.5"
    >
      Connection lost. Reconnecting…
    </p>
    """
  end

  attr :current_page, :atom, required: true

  defp less_used_links(assigns) do
    ~H"""
    <.nav_link to={~p"/rules"} current={@current_page == :rules}>Rules</.nav_link>
    <.nav_link to={~p"/import"} current={@current_page == :import}>Import</.nav_link>
    <.nav_link to={~p"/invite"} current={@current_page == :invite} class="lg:ml-auto">Invite</.nav_link>
    <.nav_link to={~p"/settings"} current={@current_page == :settings}>Settings</.nav_link>
    <.link href={~p"/sign-out"} method="delete" class="py-1 text-muted hover:text-text">Sign out</.link>
    """
  end

  attr :to, :string, required: true
  attr :class, :string, default: nil
  attr :current, :boolean, required: true
  slot :inner_block, required: true

  defp nav_link(assigns) do
    ~H"""
    <.link
      navigate={@to}
      aria-current={@current && "page"}
      class={["py-1 text-muted hover:text-text aria-[current=page]:text-text", @class]}
    >{render_slot(@inner_block)}</.link>
    """
  end
end
