defmodule SenseWeb.CategoryLive do
  @moduledoc "A category's spending, compared with the dates before or with a year earlier."
  use SenseWeb, :live_view

  import SenseWeb.{CategoryIcon, SpendingComponents}

  alias Sense.{BalanceHistory, Categories, Spending, Today, Transactions}
  alias Sense.Transactions.Filters
  alias SenseWeb.{DateRange, TransactionModal}

  @largest_limit 8
  @merchants_limit 8

  def handle_params(%{"id" => id} = params, _uri, socket) do
    user_id = socket.assigns.user_id
    today = Today.date(user_id)
    first_date = BalanceHistory.first_date(user_id) || today
    range = DateRange.from_params(params, first_date, today)
    compares_with_last_year = params["compare"] == "last_year"

    {:noreply,
     socket
     |> assign(
       today: today,
       first_date: first_date,
       compares_with_last_year: compares_with_last_year,
       range:
         if(compares_with_last_year, do: DateRange.compared_with_last_year(range), else: range),
       editing_id: nil
     )
     |> load(id)}
  end

  def handle_event("choose_category", %{"category_id" => id}, socket) do
    %{range: range, compares_with_last_year: compares_with_last_year} = socket.assigns
    path = category_path(id, DateRange.to_params(range), compares_with_last_year)
    {:noreply, push_patch(socket, to: path)}
  end

  def handle_event("choose_first_day", %{"from" => first_day}, socket) do
    {:noreply, patch_range(socket, %{by: socket.assigns.range.kind, from: first_day})}
  end

  def handle_event("choose_dates", %{"from" => from, "to" => to}, socket) do
    if from != "" and to != "" and from <= to,
      do: {:noreply, patch_range(socket, %{by: "custom", from: from, to: to})},
      else: {:noreply, socket}
  end

  def handle_event("edit_transaction", %{"id" => id}, socket) do
    {:noreply, assign(socket, editing_id: id)}
  end

  def handle_info({TransactionModal, {:edit, id}}, socket) do
    {:noreply, assign(socket, editing_id: id)}
  end

  def handle_info({TransactionModal, :saved}, socket) do
    {:noreply, load(socket, socket.assigns.category.id)}
  end

  defp patch_range(socket, range_params) do
    %{category: category, compares_with_last_year: compares_with_last_year} = socket.assigns
    push_patch(socket, to: category_path(category.id, range_params, compares_with_last_year))
  end

  defp load(socket, id) do
    %{user_id: user_id, range: range} = socket.assigns
    categories = Categories.list(user_id)

    case Enum.find(categories, &(&1.id == id)) do
      nil ->
        push_navigate(socket, to: ~p"/")

      category ->
        first_month = %{range.until | month: 1, day: 1}
        last_year = Date.shift(first_month, year: -1)

        spending = Spending.cumulative_daily_spending(user_id, range.from, range.until, id)

        previous_spending =
          Spending.cumulative_daily_spending(user_id, range.previous_from, range.previous_to, id)

        assign(socket,
          page_title: category.name,
          categories: categories,
          category: category,
          spending: spending,
          previous_spending: previous_spending,
          spent: List.last(spending).total,
          previously_spent:
            Enum.find(previous_spending, &(&1.date == range.previous_until)).total,
          months: Enum.map(0..11, &Date.shift(first_month, month: &1)),
          spending_by_month:
            Spending.net_spending_by_month(user_id, id, last_year, %{
              first_month
              | month: 12,
                day: 31
            }),
          subcategories: subcategory_rows(user_id, category, categories, range),
          top_merchants:
            Spending.list_top_merchants(user_id, range.from, range.until, @merchants_limit, id),
          largest_transactions:
            Transactions.list(
              user_id,
              %Filters{category_id: id, from: range.from, to: range.until, sort: "amount_desc"},
              @largest_limit,
              0
            )
        )
    end
  end

  # What's directly in the category is its own row, next to its subcategories.
  defp subcategory_rows(user_id, category, categories, range) do
    spent = totals_by_category_id(user_id, range.from, range.until)
    previous = totals_by_category_id(user_id, range.previous_from, range.previous_until)

    rows =
      for %{id: id} = row <- categories,
          id == category.id or row.parent_id == category.id,
          Map.has_key?(spent, id) or Map.has_key?(previous, id) do
        %{
          id: id,
          name: if(id == category.id, do: "No subcategory", else: row.name),
          spent: Map.get(spent, id, Decimal.new(0)),
          previous: Map.get(previous, id, Decimal.new(0))
        }
      end

    Enum.sort_by(rows, & &1.spent, {:desc, Decimal})
  end

  defp totals_by_category_id(user_id, from, to) do
    for %{category_id: id, total: total} <- Spending.totals_by_category(user_id, from, to),
        id != nil,
        into: %{},
        do: {id, total}
  end

  def render(assigns) do
    ~H"""
    <Layouts.app current_page={:spending}>
      <.page_header title={@category.name}>
        <.date_range_picker
          range={@range}
          first_date={@first_date}
          today={@today}
          path_for={&category_path(@category.id, &1, @compares_with_last_year)}
        />
      </.page_header>

      <div class="mb-6 flex flex-wrap items-center gap-x-6 gap-y-2">
        <form id="category" phx-change="choose_category" class="w-60">
          <select name="category_id" aria-label="Category" class="field w-full">
            <option
              :for={category <- @categories}
              :if={"Income" not in [category.name, category.parent_name]}
              value={category.id}
              selected={category.id == @category.id}
            >
              {category.full_name}
            </option>
          </select>
        </form>
        <.compare_with_links
          :if={@range.kind != "year"}
          range={@range}
          compares_with_last_year={@compares_with_last_year}
          path_for={&category_path(@category.id, DateRange.to_params(@range), &1)}
        />
      </div>

      <div class="grid grid-cols-1 gap-x-12 gap-y-9 lg:grid-cols-[minmax(0,1fr)_22.5rem]">
        <div class="space-y-9">
          <section>
            <.comparison_figures
              range={@range}
              total={@spent}
              previous_total={@previously_spent}
            />
            <.spending_comparison_chart
              range={@range}
              spending={@spending}
              previous_spending={@previous_spending}
            />
          </section>
          <.months_of_two_years
            months={@months}
            totals_by_month={@spending_by_month}
            path_for_month={&month_path(@category.id, &1)}
          />
        </div>
        <div class="space-y-9">
          <.subcategories
            :if={Enum.any?(@subcategories, &(&1.id != @category.id))}
            rows={@subcategories}
            category={@category}
            range={@range}
            compares_with_last_year={@compares_with_last_year}
          />
          <.top_merchants merchants={@top_merchants} range={@range} category_id={@category.id} />
          <.largest_transactions
            transactions={@largest_transactions}
            category={@category}
            range={@range}
          />
        </div>
      </div>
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

  attr :rows, :list, required: true
  attr :category, :map, required: true
  attr :range, DateRange, required: true
  attr :compares_with_last_year, :boolean, required: true

  defp subcategories(assigns) do
    ~H"""
    <.section title="Subcategories">
      <table class="w-full">
        <thead>
          <tr class="text-muted">
            <th class="pb-1 text-left font-normal">Name</th>
            <th class="pb-1 text-right font-normal">Spent</th>
            <th class="pb-1 pl-3 text-right font-normal whitespace-nowrap">
              {DateRange.previous_heading(@range)}
            </th>
          </tr>
        </thead>
        <tbody>
          <tr :for={row <- @rows} class={row.id != @category.id && "clickable-row"}>
            <td class="py-1.5 pr-3">
              <.link
                :if={row.id != @category.id}
                patch={category_path(row.id, DateRange.to_params(@range), @compares_with_last_year)}
                class="row-link"
              >{row.name}</.link>
              <span :if={row.id == @category.id} class="text-muted">{row.name}</span>
            </td>
            <td class="text-right">{money(row.spent)}</td>
            <td class="pl-3 text-right text-muted">{money(row.previous)}</td>
          </tr>
        </tbody>
      </table>
    </.section>
    """
  end

  attr :transactions, :list, required: true
  attr :category, :map, required: true
  attr :range, DateRange, required: true

  defp largest_transactions(assigns) do
    ~H"""
    <.section title="Largest transactions">
      <:actions>
        <.link navigate={transactions_path(@category.id, @range.from, @range.to)} class="accent-link">All transactions</.link>
      </:actions>
      <p :if={@transactions == []} class="text-muted">No transactions in these dates.</p>
      <ul>
        <li
          :for={transaction <- @transactions}
          class="clickable-row flex items-center gap-3 py-2"
        >
          <.category_icon
            name={@category.parent_name || @category.name}
            color={@category.color}
          />
          <div class="min-w-0 flex-1"><.transaction_summary transaction={transaction} /></div>
        </li>
      </ul>
    </.section>
    """
  end

  defp category_path(id, range_params, compares_with_last_year),
    do: ~p"/categories/#{id}?#{compare_params(range_params, compares_with_last_year)}"

  defp month_path(category_id, month),
    do: transactions_path(category_id, month, Date.end_of_month(month))

  defp transactions_path(category_id, from, to) do
    filters = %Filters{category_id: category_id, from: from, to: to}
    ~p"/transactions?#{Filters.to_params(filters)}"
  end
end
