defmodule SenseWeb.TransactionsLive do
  use SenseWeb, :live_view

  alias Sense.{Accounts, Categories, TransactionEditing, Transactions}
  alias Sense.Transactions.Filters
  alias SenseWeb.{PageNumber, TransactionModal}

  @page_size 100

  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: "Transactions",
       accounts: Accounts.list_open_accounts(socket.assigns.user_id),
       categories: Categories.list(socket.assigns.user_id),
       editing_id: nil
     )}
  end

  def handle_params(params, _uri, socket) do
    {:noreply,
     socket
     |> assign(
       filters: Filters.from_params(params),
       page: PageNumber.from_params(params),
       selected_ids: MapSet.new()
     )
     |> load_transactions()}
  end

  defp rename(name), do: if(String.trim(name) == "", do: %{}, else: %{"name" => name})

  defp reports_change("exclude"), do: %{"excluded" => "true"}
  defp reports_change("include"), do: %{"excluded" => "false"}
  defp reports_change("one_time"), do: %{"one_time" => "true"}
  defp reports_change("not_one_time"), do: %{"one_time" => "false"}
  defp reports_change(_), do: %{}

  defp load_transactions(socket) do
    %{user_id: user_id, filters: filters, page: page} = socket.assigns
    transactions = Transactions.list(user_id, filters, @page_size + 1, (page - 1) * @page_size)

    assign(socket,
      totals: Transactions.totals(user_id, filters),
      transactions: Enum.take(transactions, @page_size),
      has_next_page: length(transactions) > @page_size
    )
  end

  def handle_event("filter", params, socket) do
    {:noreply,
     push_patch(socket, to: transactions_path(Filters.from_params(params)), replace: true)}
  end

  def handle_event("edit_transaction", %{"id" => id}, socket) do
    {:noreply, assign(socket, editing_id: id)}
  end

  def handle_event("toggle_selected", %{"id" => id}, socket) do
    {:noreply, update(socket, :selected_ids, &MapSet.symmetric_difference(&1, MapSet.new([id])))}
  end

  def handle_event("toggle_page", _params, socket) do
    page_ids = MapSet.new(socket.assigns.transactions, & &1.id)

    selected_ids =
      if socket.assigns.selected_ids == page_ids, do: MapSet.new(), else: page_ids

    {:noreply, assign(socket, selected_ids: selected_ids)}
  end

  def handle_event("clear_selection", _params, socket) do
    {:noreply, assign(socket, selected_ids: MapSet.new())}
  end

  def handle_event("change_selected", params, socket) do
    user_id = socket.assigns.user_id
    ids = MapSet.to_list(socket.assigns.selected_ids)

    case params["category_id"] do
      "" -> :ok
      "uncategorized" -> TransactionEditing.set_category(user_id, ids, nil)
      category_id -> TransactionEditing.set_category(user_id, ids, category_id)
    end

    changes = Map.merge(rename(params["name"]), reports_change(params["reports"]))

    if changes != %{},
      do: Enum.each(ids, &({:ok, _} = TransactionEditing.update(user_id, &1, changes)))

    {:noreply, socket |> assign(selected_ids: MapSet.new()) |> load_transactions()}
  end

  def handle_info({TransactionModal, {:edit, id}}, socket) do
    {:noreply, assign(socket, editing_id: id)}
  end

  def handle_info({TransactionModal, :saved}, socket), do: {:noreply, load_transactions(socket)}

  def render(assigns) do
    ~H"""
    <Layouts.app current_page={:transactions}>
      <.page_header title="Transactions" />
      <form
        id="transaction-filters"
        phx-change="filter"
        phx-submit="filter"
        class="flex flex-wrap items-center gap-2"
      >
        <input
          type="search"
          name="search"
          value={@filters.search}
          placeholder="Name, note or amount"
          aria-label="Search"
          phx-debounce="200"
          class="field w-48"
        />
        <.filter_select
          name="account_id"
          label="All accounts"
          selected={@filters.account_id}
          options={Enum.map(@accounts, &{&1.id, &1.name})}
        />
        <.filter_select
          name="category_id"
          label="All categories"
          selected={@filters.category_id}
          options={[
            {"uncategorized", "Uncategorized"} | Enum.map(@categories, &{&1.id, &1.full_name})
          ]}
        />
        <.filter_select
          name="type"
          label="All types"
          selected={@filters.type}
          options={[{"expense", "Expenses"}, {"income", "Income"}, {"transfer", "Transfers"}]}
        />
        <input
          type="date"
          name="from"
          value={@filters.from}
          aria-label="From"
          class={["field", @filters.from == nil && "text-muted"]}
        />
        <input
          type="date"
          name="to"
          value={@filters.to}
          aria-label="To"
          class={["field", @filters.to == nil && "text-muted"]}
        />
        <div class="flex gap-2">
          <input
            :for={
              {name, value, label} <- [
                {"smallest_amount", @filters.smallest_amount, "Min $"},
                {"largest_amount", @filters.largest_amount, "Max $"}
              ]
            }
            name={name}
            value={value}
            placeholder={label}
            aria-label={label}
            inputmode="decimal"
            phx-debounce="200"
            class="field w-20"
          />
        </div>
        <.filter_select
          name="sort"
          label="Newest first"
          selected={@filters.sort}
          options={[
            {"date_asc", "Oldest first"},
            {"amount_desc", "Largest amount first"},
            {"amount_asc", "Smallest amount first"},
            {"name_asc", "Name (A–Z)"},
            {"name_desc", "Name (Z–A)"}
          ]}
        />
      </form>
      <div class="my-4 flex min-h-7.5 flex-wrap items-center gap-3 text-muted">
        <p id="transaction-totals">
          {whole_number(@totals.count)} transactions · {money(@totals.income)} in · {money(
            @totals.expenses
          )} out
        </p>
        <.link
          :if={@filters != %Filters{sort: @filters.sort}}
          patch={transactions_path(%Filters{sort: @filters.sort})}
          class="accent-link"
        >Clear filters</.link>
        <a
          :if={@totals.count > 0}
          href={~p"/transactions/export?#{Filters.to_params(@filters)}"}
          download
          class="accent-link"
        >Export CSV</a>
        <form
          :if={MapSet.size(@selected_ids) > 0}
          id="selected-transactions"
          phx-submit="change_selected"
          class="flex flex-wrap items-center gap-2 lg:ml-auto"
        >
          <span class="whitespace-nowrap">{MapSet.size(@selected_ids)} selected</span>
          <select name="category_id" aria-label="New category" class="field w-40">
            <option value="">Set category…</option>
            <option value="uncategorized">Uncategorized</option>
            <option :for={category <- @categories} value={category.id}>{category.full_name}</option>
          </select>
          <input name="name" aria-label="New name" placeholder="Rename to…" class="field w-36" />
          <select name="reports" aria-label="Reports" class="field w-40">
            <option value="">Reports…</option>
            <option value="exclude">Exclude</option>
            <option value="include">Include</option>
            <option value="one_time">One-time</option>
            <option value="not_one_time">Not one-time</option>
          </select>
          <button class="button">Apply</button>
          <button type="button" phx-click="clear_selection" class="button-link">Clear</button>
        </form>
      </div>
      <.entries_table entries={@transactions} show_account selected_ids={@selected_ids} />
      <.page_links
        page={@page}
        has_next_page={@has_next_page}
        path_for={&transactions_path(@filters, &1)}
      />
      <.live_component
        :if={@editing_id}
        module={TransactionModal}
        id="transaction-modal"
        user_id={@user_id}
        transaction_id={@editing_id}
        categories={@categories}
      />
    </Layouts.app>
    """
  end

  attr :name, :string, required: true
  attr :label, :string, required: true
  attr :selected, :string, required: true
  attr :options, :list, required: true

  defp filter_select(assigns) do
    ~H"""
    <select
      name={@name}
      aria-label={@label}
      class={["field w-36", @selected in [nil, ""] && "text-muted"]}
    >
      <option value="">{@label}</option>
      <option :for={{value, text} <- @options} value={value} selected={value == @selected}>
        {text}
      </option>
    </select>
    """
  end

  defp transactions_path(filters), do: ~p"/transactions?#{Filters.to_params(filters)}"

  defp transactions_path(filters, page) do
    ~p"/transactions?#{Map.put(Filters.to_params(filters), "page", page)}"
  end
end
