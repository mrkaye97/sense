defmodule SenseWeb.SpendingLive do
  @moduledoc "All spending, compared with the dates before or with a year earlier."
  use SenseWeb, :live_view

  import SenseWeb.{CategoryIcon, SpendingComponents}

  alias Sense.{BalanceHistory, Categories, Spending, Today}
  alias Sense.Transactions.Filters
  alias SenseWeb.{DateRange, TransactionModal}

  @largest_limit 8
  @merchants_limit 12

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
       page_title: "Spending",
       today: today,
       first_date: first_date,
       range: range,
       compares_with_last_year: compares_with_last_year,
       editing_id: nil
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

  def handle_event("edit_transaction", %{"id" => id}, socket) do
    {:noreply, assign(socket, editing_id: id)}
  end

  def handle_info({TransactionModal, {:edit, id}}, socket) do
    {:noreply, assign(socket, editing_id: id)}
  end

  def handle_info({TransactionModal, :saved}, socket), do: {:noreply, load(socket)}

  defp patch_range(socket, range_params),
    do:
      push_patch(socket, to: spending_path(range_params, socket.assigns.compares_with_last_year))

  defp load(socket) do
    %{user_id: user_id, range: range} = socket.assigns
    first_month = %{range.until | month: 1, day: 1}
    categories = Categories.list(user_id)
    spending = Spending.cumulative_daily_spending(user_id, range.from, range.until)

    previous_spending =
      Spending.cumulative_daily_spending(user_id, range.previous_from, range.previous_to)

    spent_by_month =
      user_id
      |> Spending.monthly_income_and_expenses(
        Date.shift(first_month, year: -1),
        %{first_month | month: 12, day: 31}
      )
      |> Map.new(&{&1.month, &1.expenses})

    assign(socket,
      categories: categories,
      categories_by_id: Map.new(categories, &{&1.id, &1}),
      spending: spending,
      previous_spending: previous_spending,
      spent: List.last(spending).total,
      previously_spent: Enum.find(previous_spending, &(&1.date == range.previous_until)).total,
      totals: Spending.totals_by_top_level_category(user_id, range.from, range.until),
      previous_totals:
        Spending.totals_by_top_level_category(user_id, range.previous_from, range.previous_until),
      months: Enum.map(0..11, &Date.shift(first_month, month: &1)),
      spent_by_month: spent_by_month,
      top_merchants:
        Spending.list_top_merchants(user_id, range.from, range.until, @merchants_limit),
      largest_transactions:
        Spending.list_largest_transaction_by_category(
          user_id,
          range.from,
          range.until,
          @largest_limit
        )
    )
  end

  def render(assigns) do
    ~H"""
    <Layouts.app current_page={:spending}>
      <.page_header title="Spending">
        <.date_range_picker
          range={@range}
          first_date={@first_date}
          today={@today}
          path_for={&spending_path(&1, @compares_with_last_year)}
        />
      </.page_header>

      <.compare_with_links
        :if={@range.kind != "year"}
        class="mb-6"
        range={@range}
        compares_with_last_year={@compares_with_last_year}
        path_for={&spending_path(DateRange.to_params(@range), &1)}
      />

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
          <.spending_by_category
            range={@range}
            totals={@totals}
            previous_totals={@previous_totals}
            categories_by_id={@categories_by_id}
            compares_with_last_year={@compares_with_last_year}
          />
          <div>
            <.months_of_two_years
              months={@months}
              totals_by_month={@spent_by_month}
              path_for_month={
                &spending_path(%{by: "month", from: Date.to_iso8601(&1)}, @compares_with_last_year)
              }
            />
            <p class="mt-3 text-xs text-muted">
              Months can add up to more than the year, because money back in a later month only lowers the year's total.
            </p>
          </div>
        </div>
        <div class="space-y-9">
          <.top_merchants merchants={@top_merchants} range={@range} />
          <.section title="Largest in each category">
            <:actions>
              <.link navigate={transactions_path(@range.from, @range.to)} class="accent-link">All transactions</.link>
            </:actions>
            <p :if={@largest_transactions == []} class="text-muted">No spending in these dates.</p>
            <ul>
              <li
                :for={transaction <- @largest_transactions}
                class="clickable-row flex items-center gap-3 py-2"
              >
                <.category_icon name={transaction.category_name} color={transaction.category_color} />
                <div class="min-w-0 flex-1"><.transaction_summary transaction={transaction} /></div>
              </li>
            </ul>
          </.section>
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

  defp spending_path(range_params, compares_with_last_year),
    do: ~p"/spending?#{compare_params(range_params, compares_with_last_year)}"

  defp transactions_path(from, to),
    do: ~p"/transactions?#{Filters.to_params(%Filters{type: "expense", from: from, to: to})}"
end
