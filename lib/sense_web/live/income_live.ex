defmodule SenseWeb.IncomeLive do
  @moduledoc "Income and where it's from, compared with the dates before or with a year earlier."
  use SenseWeb, :live_view

  import SenseWeb.SpendingComponents

  alias Sense.{BalanceHistory, Categories, Spending, Today}
  alias Sense.Transactions.Filters
  alias SenseWeb.DateRange

  def handle_params(params, _uri, socket) do
    user_id = socket.assigns.user_id
    today = Today.date(user_id)
    first_date = BalanceHistory.first_date(user_id) || today
    range = DateRange.from_params(Map.put_new(params, "by", "year"), first_date, today)
    compares_with_last_year = params["compare"] == "last_year"

    range =
      if compares_with_last_year, do: DateRange.compared_with_last_year(range), else: range

    {:noreply,
     socket
     |> assign(
       page_title: "Income",
       today: today,
       first_date: first_date,
       range: range,
       compares_with_last_year: compares_with_last_year
     )
     |> load()}
  end

  def handle_event("choose_first_day", %{"from" => first_day}, socket) do
    {:noreply, patch_range(socket, %{by: socket.assigns.range.kind, from: first_day})}
  end

  def handle_event("choose_dates", %{"from" => from, "to" => to}, socket) do
    if from != "" and to != "" and from <= to,
      do: {:noreply, patch_range(socket, %{by: "custom", from: from, to: to})},
      else: {:noreply, socket}
  end

  defp patch_range(socket, range_params),
    do: push_patch(socket, to: income_path(range_params, socket.assigns.compares_with_last_year))

  defp load(socket) do
    %{user_id: user_id, range: range} = socket.assigns
    first_month = %{range.until | month: 1, day: 1}

    income = Spending.cumulative_daily_income(user_id, range.from, range.until)

    previous_income =
      Spending.cumulative_daily_income(user_id, range.previous_from, range.previous_to)

    categories = Categories.list(user_id)

    assign(socket,
      income: income,
      previous_income: previous_income,
      total: List.last(income).total,
      previous_total: Enum.find(previous_income, &(&1.date == range.previous_until)).total,
      sources: source_rows(user_id, range),
      months: Enum.map(0..11, &Date.shift(first_month, month: &1)),
      income_by_month:
        Spending.income_by_month(
          user_id,
          Date.shift(first_month, year: -1),
          %{first_month | month: 12, day: 31}
        ),
      income_category_id:
        Enum.find_value(categories, &((&1.name == "Income" and &1.parent_id == nil) && &1.id)),
      refunded: categories_with_more_refunds_than_spending(user_id, range, categories)
    )
  end

  defp source_rows(user_id, range) do
    zero = Decimal.new(0)
    current = Spending.income_by_source(user_id, range.from, range.until)
    previous = Spending.income_by_source(user_id, range.previous_from, range.previous_until)

    current
    |> Map.merge(previous, fn _source, total, _previous -> total end)
    |> Map.keys()
    |> Enum.map(
      &%{name: &1, total: Map.get(current, &1, zero), previous: Map.get(previous, &1, zero)}
    )
    |> Enum.sort_by(&{Decimal.to_float(&1.total), Decimal.to_float(&1.previous)}, :desc)
  end

  # The dashboard counts these as income.
  defp categories_with_more_refunds_than_spending(user_id, range, categories) do
    names = Map.new(categories, &{&1.id, &1.name})

    totals =
      user_id
      |> Spending.totals_by_category(range.from, range.until)
      |> Enum.group_by(&names[&1.top_level_category_id], & &1.total)

    for {name, amounts} <- totals,
        name not in [nil, "Income"],
        total = Enum.reduce(amounts, &Decimal.add/2),
        Decimal.negative?(total),
        do: %{name: name, amount: Decimal.negate(total)}
  end

  def render(assigns) do
    ~H"""
    <Layouts.app current_page={:income}>
      <.page_header title="Income">
        <.date_range_picker
          range={@range}
          first_date={@first_date}
          today={@today}
          path_for={&income_path(&1, @compares_with_last_year)}
        />
      </.page_header>

      <.compare_with_links
        :if={@range.kind != "year"}
        class="mb-6"
        range={@range}
        compares_with_last_year={@compares_with_last_year}
        path_for={&income_path(DateRange.to_params(@range), &1)}
      />

      <div class="grid grid-cols-1 gap-x-12 gap-y-9 lg:grid-cols-[minmax(0,1fr)_22.5rem]">
        <div class="space-y-9">
          <section>
            <.comparison_figures
              range={@range}
              total={@total}
              previous_total={@previous_total}
              more_is_better
            />
            <.spending_comparison_chart
              range={@range}
              label="Total income"
              spending={@income}
              previous_spending={@previous_income}
            />
          </section>
          <.months_of_two_years
            months={@months}
            totals_by_month={@income_by_month}
            path_for_month={&transactions_path(@income_category_id, &1, Date.end_of_month(&1))}
          />
        </div>
        <.section title="Where it's from">
          <:actions>
            <.link
              navigate={transactions_path(@income_category_id, @range.from, @range.to)}
              class="accent-link"
            >All transactions</.link>
          </:actions>
          <p :if={@sources == []} class="text-muted">No income in these dates.</p>
          <table :if={@sources != []} id="income-sources" class="w-full table-fixed">
            <thead>
              <tr class="text-muted">
                <th class="pb-1 text-left font-normal">Name</th>
                <th class="w-26 pb-1 text-right font-normal">Income</th>
                <th class="w-30 pb-1 text-right font-normal whitespace-nowrap">
                  {DateRange.previous_heading(@range)}
                </th>
              </tr>
            </thead>
            <tbody>
              <tr :for={source <- @sources}>
                <td class="truncate py-1.5" title={source.name}>{source.name}</td>
                <td class="text-right">{money(source.total)}</td>
                <td class="text-right text-muted">{money(source.previous)}</td>
              </tr>
            </tbody>
          </table>
          <p :if={@refunded != []} class="mt-3 text-xs text-muted">
            The dashboard also counts {money(
              Enum.reduce(@refunded, Decimal.new(0), &Decimal.add(&1.amount, &2))
            )} from categories with more money back than spent: {Enum.map_join(
              @refunded,
              ", ",
              & &1.name
            )}.
          </p>
        </.section>
      </div>
    </Layouts.app>
    """
  end

  defp income_path(range_params, compares_with_last_year),
    do: ~p"/income?#{compare_params(range_params, compares_with_last_year)}"

  defp transactions_path(category_id, from, to) do
    filters = %Filters{category_id: category_id, type: "income", from: from, to: to}
    ~p"/transactions?#{Filters.to_params(filters)}"
  end
end
