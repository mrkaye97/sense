defmodule SenseWeb.CategoryLive do
  @moduledoc "A category's spending, compared with the dates before or with a year earlier."
  use SenseWeb, :live_view

  import SenseWeb.{CategoryIcon, SpendingComponents}

  alias Sense.{BalanceHistory, Categories, Spending, Today, Transactions}
  alias Sense.Transactions.Filters
  alias SenseWeb.{DateRange, TransactionModal}

  @largest_limit 8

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
    <Layouts.app current_page={:dashboard}>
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
        <nav :if={@range.kind != "year"} aria-label="Compare with" class="flex gap-4">
          <span class="py-1 text-muted">Compare with</span>
          <.link
            :for={
              {label, last_year} <- [{previous_choice(@range.kind), false}, {"A year earlier", true}]
            }
            patch={category_path(@category.id, DateRange.to_params(@range), last_year)}
            aria-current={last_year == @compares_with_last_year && "true"}
            class="py-1 text-muted hover:text-text aria-[current=true]:text-text"
          >{label}</.link>
        </nav>
      </div>

      <div class="grid grid-cols-1 gap-x-12 gap-y-9 lg:grid-cols-[minmax(0,1fr)_22.5rem]">
        <div class="space-y-9">
          <section>
            <.comparison_figures
              range={@range}
              spent={@spent}
              previously_spent={@previously_spent}
            />
            <.spending_comparison_chart
              range={@range}
              spending={@spending}
              previous_spending={@previous_spending}
            />
          </section>
          <.months_of_two_years
            category={@category}
            months={@months}
            spending_by_month={@spending_by_month}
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

  attr :range, DateRange, required: true
  attr :spent, Decimal, required: true
  attr :previously_spent, Decimal, required: true

  defp comparison_figures(assigns) do
    difference = Decimal.sub(assigns.spent, assigns.previously_spent)

    assigns =
      assign(assigns,
        difference: Decimal.abs(difference),
        is_less: Decimal.negative?(difference)
      )

    ~H"""
    <dl id="comparison" class="mb-5 grid gap-x-6 gap-y-4 *:min-h-18 sm:grid-cols-3">
      <.figure label={DateRange.label(@range)} value={money(@spent)}>
        <span :if={@range.in_progress}>so far</span>
      </.figure>
      <.figure
        label={DateRange.previous_label(@range)}
        value={money(@previously_spent)}
      >
        <span :if={@range.in_progress}>by {DateRange.previous_until_label(@range)}</span>
      </.figure>
      <.figure
        label="Difference"
        value={"#{money(@difference)} #{if @is_less, do: "less", else: "more"}"}
        class={@is_less && "text-positive"}
      >
        <span :if={Decimal.positive?(@previously_spent)}>
          {percent(@difference, @previously_spent)}
        </span>
      </.figure>
    </dl>
    """
  end

  attr :category, :map, required: true
  attr :months, :list, required: true
  attr :spending_by_month, :map, required: true

  defp months_of_two_years(assigns) do
    zero = Decimal.new(0)

    rows =
      for month <- assigns.months do
        %{
          month: month,
          spent: Map.get(assigns.spending_by_month, month, zero),
          previous: Map.get(assigns.spending_by_month, Date.shift(month, year: -1), zero)
        }
      end

    largest = rows |> Enum.flat_map(&[&1.spent, &1.previous]) |> Enum.reduce(&Decimal.max/2)
    assigns = assign(assigns, rows: rows, largest: largest, year: hd(assigns.months).year)

    ~H"""
    <.section title="Month by month">
      <:actions>
        <ul class="flex gap-4 text-xs text-muted" aria-hidden="true">
          <li class="flex items-center gap-1.5">
            <span class="size-2.5 rounded-xs bg-expenses"></span>{@year - 1}
          </li>
          <li class="flex items-center gap-1.5">
            <span class="size-2.5 rounded-xs bg-income"></span>{@year}
          </li>
        </ul>
      </:actions>
      <ul id="months" class="grid grid-cols-12 gap-1 text-center text-xs">
        <li :for={row <- @rows}>
          <div class="group relative flex h-28 gap-0.5 border-b border-line">
            <div
              class={[
                "pointer-events-none absolute bottom-full z-10 mb-1 hidden rounded-md border border-edge bg-raised px-3 py-2 text-left whitespace-nowrap group-hover:block group-has-focus-visible:block",
                tooltip_position(row.month.month)
              ]}
              aria-hidden="true"
            >
              <p class="mb-1 text-muted">{Calendar.strftime(row.month, "%B")}</p>
              <div class="grid grid-cols-[auto_auto_auto] items-center gap-x-2 gap-y-0.5">
                <span class="size-2.5 rounded-xs bg-expenses"></span>
                <span>{@year - 1}</span>
                <span class="pl-2 text-right">{money(row.previous)}</span>
                <span class="size-2.5 rounded-xs bg-income"></span>
                <span>{@year}</span>
                <span class="pl-2 text-right">{money(row.spent)}</span>
              </div>
            </div>
            <.link
              :for={
                {month, amount, bar_class} <- [
                  {Date.shift(row.month, year: -1), row.previous, "ml-auto bg-expenses"},
                  {row.month, row.spent, "bg-income"}
                ]
              }
              navigate={month_path(@category.id, month)}
              aria-label={"#{month(month)}: #{money(amount)}"}
              class="flex flex-1 items-end hover:bg-raised"
            >
              <span
                class={["w-full max-w-5 rounded-t", bar_class]}
                style={"height: #{percent_of(amount, @largest)}%"}
              ></span>
            </.link>
          </div>
          <p class="mt-1 leading-5">{Calendar.strftime(row.month, "%b")}</p>
          <div class="hidden sm:block" aria-hidden="true">
            <.link
              navigate={month_path(@category.id, row.month)}
              tabindex="-1"
              class="block hover:underline"
            >{money(row.spent, decimals: 0)}</.link>
            <.link
              navigate={month_path(@category.id, Date.shift(row.month, year: -1))}
              tabindex="-1"
              class="block text-muted hover:underline"
            >{money(row.previous, decimals: 0)}</.link>
          </div>
        </li>
      </ul>
    </.section>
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
            <th class="pb-1 text-right font-normal">Before</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={row <- @rows}>
            <td class="py-1.5 pr-3">
              <.link
                :if={row.id != @category.id}
                patch={category_path(row.id, DateRange.to_params(@range), @compares_with_last_year)}
                class="hover:underline"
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
          class="relative flex items-center gap-3 py-2 hover:bg-raised"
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

  defp previous_choice("custom"), do: "The days before"
  defp previous_choice(kind), do: "The #{kind} before"

  defp category_path(id, range_params, compares_with_last_year) do
    params =
      if compares_with_last_year,
        do: Map.put(range_params, :compare, "last_year"),
        else: range_params

    ~p"/categories/#{id}?#{params}"
  end

  # The first and last months' tooltips would reach past the edge of a phone if centred.
  defp tooltip_position(month) when month <= 3, do: "left-0"
  defp tooltip_position(month) when month >= 10, do: "right-0"
  defp tooltip_position(_month), do: "left-1/2 -translate-x-1/2"

  defp month_path(category_id, month),
    do: transactions_path(category_id, month, Date.end_of_month(month))

  defp transactions_path(category_id, from, to) do
    filters = %Filters{category_id: category_id, from: from, to: to}
    ~p"/transactions?#{Filters.to_params(filters)}"
  end
end
