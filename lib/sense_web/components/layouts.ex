defmodule SenseWeb.Layouts do
  use SenseWeb, :html

  embed_templates "layouts/*"

  attr :current_page, :atom, default: nil
  slot :inner_block, required: true

  def app(assigns) do
    ~H"""
    <header class="mx-auto max-w-6xl px-4 pt-3">
      <nav aria-label="Main" class="flex items-center gap-x-2.5 sm:gap-x-6">
        <.nav_link
          :for={{label, pages} <- sections()}
          to={hd(pages).path}
          current={Enum.any?(pages, &(&1.page == @current_page))}
        >{label}</.nav_link>
        <details
          id="account-menu"
          phx-click-away={JS.remove_attribute("open")}
          phx-window-keydown={JS.remove_attribute("open")}
          phx-key="Escape"
          class="relative ml-auto"
        >
          <summary
            aria-label="Settings and more"
            class={[
              "py-1 before:hidden hover:text-text",
              if(@current_page in [:invite, :settings], do: "text-text", else: "text-muted")
            ]}
          >
            <svg
              viewBox="0 0 20 20"
              class="size-5"
              fill="none"
              stroke="currentColor"
              stroke-width="1.5"
            >
              <circle cx="10" cy="7" r="3" /><path
                d="M4 17c.6-3.2 3-5 6-5s5.4 1.8 6 5"
                stroke-linecap="round"
              />
            </svg>
          </summary>
          <div class="absolute top-full right-0 z-20 flex w-36 flex-col rounded-md border border-edge bg-raised px-3 py-1.5 shadow-lg shadow-black/30 *:py-1.5">
            <.nav_link to={~p"/settings"} current={@current_page == :settings}>Settings</.nav_link>
            <.nav_link to={~p"/invite"} current={@current_page == :invite}>Invite</.nav_link>
            <.link href={~p"/sign-out"} method="delete" class="text-muted hover:text-text">Sign out</.link>
          </div>
        </details>
      </nav>
      <nav
        :for={{label, [_, _ | _] = pages} <- sections()}
        :if={Enum.any?(pages, &(&1.page == @current_page))}
        aria-label={label}
        class="mt-1 flex gap-x-5 border-t border-line pt-1"
      >
        <.nav_link :for={page <- pages} to={page.path} current={page.page == @current_page}>{page.name}</.nav_link>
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

  defp sections do
    [
      {"Dashboard", [%{page: :dashboard, name: "Dashboard", path: ~p"/"}]},
      {"Transactions",
       [
         %{page: :transactions, name: "All", path: ~p"/transactions"},
         %{page: :rules, name: "Rules", path: ~p"/rules"},
         %{page: :import, name: "Import", path: ~p"/import"}
       ]},
      {"Cash flow",
       [
         %{page: :spending, name: "Spending", path: ~p"/spending"},
         %{page: :income, name: "Income", path: ~p"/income"},
         %{page: :budgets, name: "Budgets", path: ~p"/budgets"}
       ]},
      {"Net worth",
       [
         %{page: :accounts, name: "Accounts", path: ~p"/accounts"},
         %{page: :investments, name: "Investments", path: ~p"/investments"},
         %{page: :retirement, name: "Retirement", path: ~p"/retirement"}
       ]}
    ]
  end

  attr :to, :string, required: true
  attr :current, :boolean, required: true
  slot :inner_block, required: true

  defp nav_link(assigns) do
    ~H"""
    <.link
      navigate={@to}
      aria-current={@current && "page"}
      class="py-1 whitespace-nowrap text-muted hover:text-text aria-[current=page]:text-text"
    >{render_slot(@inner_block)}</.link>
    """
  end
end
