defmodule SenseWeb.Layouts do
  use SenseWeb, :html

  embed_templates "layouts/*"

  attr :current_page, :atom, default: nil
  slot :inner_block, required: true

  def app(assigns) do
    ~H"""
    <header>
      <nav class="mx-auto flex max-w-6xl flex-wrap items-center gap-x-6 px-4 pt-3">
        <.nav_link to={~p"/"} current={@current_page == :dashboard}>Dashboard</.nav_link>
        <.nav_link to={~p"/transactions"} current={@current_page == :transactions}>Transactions</.nav_link>
        <.nav_link to={~p"/budgets"} current={@current_page == :budgets}>Budgets</.nav_link>
        <.nav_link to={~p"/spending"} current={@current_page == :spending}>Spending</.nav_link>
        <.nav_link to={~p"/income"} current={@current_page == :income}>Income</.nav_link>
        <.nav_link to={~p"/investments"} current={@current_page == :investments}>Investments</.nav_link>
        <.nav_link to={~p"/retirement"} current={@current_page == :retirement}>Retirement</.nav_link>
        <.nav_link to={~p"/accounts"} current={@current_page == :accounts}>Accounts</.nav_link>
        <.nav_link to={~p"/rules"} current={@current_page == :rules}>Rules</.nav_link>
        <.nav_link to={~p"/import"} current={@current_page == :import}>Import</.nav_link>
        <div class="ml-auto">
          <.nav_link to={~p"/invite"} current={@current_page == :invite}>Invite</.nav_link>
        </div>
        <.link
          href={~p"/sign-out"}
          method="delete"
          class="py-1 text-muted hover:text-text"
        >Sign out</.link>
      </nav>
    </header>
    <main class="mx-auto max-w-6xl px-4 py-5">{render_slot(@inner_block)}</main>
    <p
      id="connection-lost"
      role="status"
      hidden
      phx-disconnected={JS.show()}
      phx-connected={JS.hide()}
      class="fixed right-4 bottom-4 rounded border border-line bg-surface px-3 py-1.5"
    >
      Connection lost. Reconnecting…
    </p>
    """
  end

  attr :to, :string, required: true
  attr :current, :boolean, required: true
  slot :inner_block, required: true

  defp nav_link(assigns) do
    ~H"""
    <.link
      navigate={@to}
      aria-current={@current && "page"}
      class="py-1 text-muted hover:text-text aria-[current=page]:text-text"
    >{render_slot(@inner_block)}</.link>
    """
  end
end
