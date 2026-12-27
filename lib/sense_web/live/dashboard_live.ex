defmodule SenseWeb.DashboardLive do
  use SenseWeb, :live_view

  import SenseWeb.{CategoryIcon, LineChart, SpendingComponents}

  alias Sense.{
    Accounts,
    BalanceHistory,
    Budgets,
    Categories,
    Spending,
    Today,
    TransactionEditing,
    Transactions,
    TransactionWarnings
  }

  alias Sense.Transactions.Filters
  alias SenseWeb.{DateRange, Period, TransactionModal}

  @review_limit 6
  @percent_used_when_close_to_limit 80
  @recent_limit 8
  @fewest_months_shown 6
  @most_months_shown 12

  def handle_params(params, _uri, socket) do
    user_id = socket.assigns.user_id
    today = Today.date(user_id)
    first_date = BalanceHistory.first_date(user_id) || today

    {:noreply,
     socket
     |> assign(
       page_title: "Dashboard",
       today: today,
       first_date: first_date,
       period: Period.key(params),
       range: DateRange.from_params(params, first_date, today),
       shows_all_to_review: false,
       chosen_category_ids: %{},
       editing_id: nil
     )
     |> load()}
  end

  def handle_event("choose_first_day", %{"from" => first_day}, socket) do
    %{period: period, range: range} = socket.assigns
    {:noreply, push_patch(socket, to: dashboard_path(period, %{by: range.kind, from: first_day}))}
  end

  def handle_event("choose_dates", %{"from" => from, "to" => to}, socket) do
    params = %{by: "custom", from: from, to: to}

    if from != "" and to != "" and from <= to,
      do: {:noreply, push_patch(socket, to: dashboard_path(socket.assigns.period, params))},
      else: {:noreply, socket}
  end

  def handle_event("create_budget", _params, socket) do
    Budgets.create(socket.assigns.user_id, socket.assigns.range.from)
    {:noreply, load(socket)}
  end

  def handle_event("edit_transaction", %{"id" => id}, socket) do
    {:noreply, assign(socket, editing_id: id)}
  end

  def handle_event("dismiss_warning", %{"id" => id, "kind" => kind}, socket) do
    TransactionWarnings.dismiss(socket.assigns.user_id, id, kind)
    {:noreply, load(socket)}
  end

  def handle_event("exclude_duplicate", %{"id" => id}, socket) do
    {:ok, _} = TransactionEditing.update(socket.assigns.user_id, id, %{"excluded" => "true"})
    {:noreply, load(socket)}
  end

  def handle_event("show_all_to_review", _params, socket) do
    {:noreply, assign(socket, shows_all_to_review: true)}
  end

  def handle_event("choose_categories", %{"category_ids" => category_ids}, socket) do
    {:noreply, assign(socket, chosen_category_ids: category_ids)}
  end

  def handle_event("confirm_categories", %{"category_ids" => category_ids} = params, socket) do
    confirmed =
      case params do
        %{"transaction_id" => transaction_id} -> Map.take(category_ids, [transaction_id])
        _ -> category_ids
      end

    confirmed
    |> Enum.reject(fn {_transaction_id, category_id} -> category_id == "" end)
    |> Enum.group_by(&elem(&1, 1), &elem(&1, 0))
    |> Enum.each(fn {category_id, transaction_ids} ->
      TransactionEditing.set_category(socket.assigns.user_id, transaction_ids, category_id)
    end)

    {:noreply, socket |> assign(chosen_category_ids: category_ids) |> load()}
  end

  def handle_info({TransactionModal, {:edit, id}}, socket) do
    {:noreply, assign(socket, editing_id: id)}
  end

  def handle_info({TransactionModal, :saved}, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    %{user_id: user_id, today: today, period: period, range: range} = socket.assigns
    accounts = Accounts.list_open_accounts(user_id)
    categories = Categories.list(user_id)

    assign(socket,
      accounts: accounts,
      net_worth: Accounts.net_worth(accounts),
      net_worth_history:
        BalanceHistory.net_worth(user_id, Period.first_date(period, user_id, today), today),
      spending: Spending.cumulative_daily_spending(user_id, range.from, range.until),
      previous_spending:
        Spending.cumulative_daily_spending(user_id, range.previous_from, range.previous_to),
      totals: Spending.totals_by_top_level_category(user_id, range.from, range.until),
      previous_totals:
        Spending.totals_by_top_level_category(user_id, range.previous_from, range.previous_until),
      pending: Spending.pending_spending(user_id, range.from, range.until),
      budget: if(range.kind == "month", do: Budgets.get(user_id, range.from)),
      yearly_budgets:
        if(range.kind in ~w(month year), do: Budgets.list_yearly(user_id, range.until), else: []),
      months:
        Spending.monthly_income_and_expenses(user_id, first_month_shown(range), range.until),
      categories: categories,
      categories_by_id: Map.new(categories, &{&1.id, &1}),
      warnings: TransactionWarnings.list(user_id, today),
      to_review: Spending.list_transactions_to_review(user_id),
      recent:
        Transactions.list(
          user_id,
          %Filters{from: range.from, to: range.until},
          @recent_limit,
          0
        )
    )
  end

  defp first_month_shown(range) do
    months = (range.until.year - range.from.year) * 12 + range.until.month - range.from.month + 1
    shown = months |> max(@fewest_months_shown) |> min(@most_months_shown)
    range.until |> Date.beginning_of_month() |> Date.shift(month: 1 - shown)
  end

  def render(assigns) do
    ~H"""
    <Layouts.app current_page={:dashboard}>
      <.page_header title={DateRange.label(@range)}>
        <.date_range_picker
          range={@range}
          first_date={@first_date}
          today={@today}
          path_for={&dashboard_path(@period, &1)}
        />
      </.page_header>

      <div class="space-y-9">
        <p :if={@accounts == []} class="text-muted">
          <.link navigate={~p"/accounts"} class="accent-link">Add an account</.link>
          to see your spending, income and net worth here.
        </p>
        <.needs_attention
          :if={@warnings != [] or @to_review != []}
          warnings={@warnings}
          to_review={@to_review}
          shows_all_to_review={@shows_all_to_review}
          chosen_category_ids={@chosen_category_ids}
          categories={@categories}
          categories_by_id={@categories_by_id}
        />
        <.spending_over_time
          range={@range}
          spending={@spending}
          previous_spending={@previous_spending}
          pending={@pending}
          budget={@budget}
          income={income(@totals)}
          net_cash={Accounts.net_cash(@accounts)}
        />
        <div class="grid grid-cols-1 gap-x-12 gap-y-9 lg:grid-cols-[minmax(0,1fr)_22.5rem]">
          <div class="space-y-9">
            <.budget :if={@range.kind == "month"} budget={@budget} range={@range} />
            <.yearly_budgets
              :if={@yearly_budgets != []}
              categories={@yearly_budgets}
              range={@range}
            />
            <.spending_by_category
              :if={@range.kind != "month"}
              range={@range}
              totals={@totals}
              previous_totals={@previous_totals}
              categories_by_id={@categories_by_id}
            />
          </div>
          <div class="space-y-9">
            <.income_and_expenses months={@months} />
            <.net_worth
              net_worth={@net_worth}
              history={@net_worth_history}
              period={@period}
              range={@range}
            />
            <.recent_transactions :if={@to_review == []} transactions={@recent} />
          </div>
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
  attr :spending, :list, required: true
  attr :previous_spending, :list, required: true
  attr :pending, Decimal, required: true
  attr :budget, :map, required: true
  attr :income, Decimal, required: true
  attr :net_cash, Decimal, required: true

  defp spending_over_time(assigns) do
    %{range: range, budget: budget, income: income} = assigns
    spent = List.last(assigns.spending).total

    same_day =
      if range.in_progress,
        do: Enum.at(assigns.previous_spending, length(assigns.spending) - 1)

    previously_spent = (same_day || List.last(assigns.previous_spending)).total
    budgeted = budget && total(budget.categories, & &1.available)
    left = budgeted && Decimal.sub(budgeted, spent)
    days_left = range.in_progress && Date.diff(range.to, range.until) + 1

    assigns =
      assign(assigns,
        spent: spent,
        difference: Decimal.sub(spent, previously_spent),
        days_left: days_left,
        budgeted: budgeted,
        left: left,
        left_per_day:
          left && days_left && left |> Decimal.sub(assigns.pending) |> Decimal.div(days_left),
        saved: Decimal.sub(income, spent)
      )

    ~H"""
    <section>
      <dl class="mb-5 grid grid-cols-2 gap-x-6 gap-y-4 lg:grid-cols-4">
        <.figure
          label="Spent"
          value={report_link(%{path: ~p"/spending?#{DateRange.to_params(@range)}", amount: @spent})}
        >
          <span :if={Decimal.equal?(@difference, 0)}>The same as</span>
          <span
            :if={not Decimal.equal?(@difference, 0)}
            class={Decimal.negative?(@difference) && "text-positive"}
          >{money(Decimal.abs(@difference))} {if Decimal.negative?(@difference),
            do: "less",
            else: "more"}</span>
          {unless Decimal.equal?(@difference, 0), do: "than"} {if @days_left,
            do: "by #{DateRange.previous_until_label(@range)}",
            else: "in #{DateRange.previous_label(@range)}"}
        </.figure>
        <.figure
          label="Income"
          value={report_link(%{path: ~p"/income?#{DateRange.to_params(@range)}", amount: @income})}
        >
          <span :if={@budget && @budget.expected_income}>of {money(@budget.expected_income)} expected</span>
        </.figure>
        <.figure
          :if={@budget}
          label="Left in budget"
          value={money(@left)}
          class={Decimal.negative?(@left) && "text-negative"}
        >
          <span :if={@days_left}>{if @days_left > 1 and Decimal.positive?(@left_per_day),
            do: "#{money(@left_per_day, decimals: 0)} a day for #{@days_left} days",
            else: days_to_go(@days_left)}</span>
          <span :if={@days_left && Decimal.positive?(@pending)}> · {money(@pending)} pending</span>
          <span :if={!@days_left}>of {money(@budgeted)}</span>
        </.figure>
        <.figure
          :if={!@budget}
          label="Income minus spending"
          value={money(@saved)}
          class={Decimal.negative?(@saved) && "text-negative"}
        >
          <span :if={Decimal.positive?(@saved)}>{percent(@saved, @income)} of income</span>
        </.figure>
        <.figure
          label="Net cash"
          value={money(@net_cash)}
          class={Decimal.negative?(@net_cash) && "text-negative"}
        >
          After paying off cards
        </.figure>
      </dl>
      <.spending_comparison_chart
        range={@range}
        spending={@spending}
        previous_spending={@previous_spending}
        budgeted={@budgeted}
      />
    </section>
    """
  end

  defp report_link(assigns) do
    ~H"""
    <.link navigate={@path} class="hover:underline">{money(@amount)}</.link>
    """
  end

  # A category with more money in than out counts as income.
  defp income(totals) do
    totals
    |> Map.values()
    |> Enum.filter(&Decimal.negative?/1)
    |> total(&Decimal.negate/1)
  end

  attr :budget, :map, required: true
  attr :range, DateRange, required: true

  defp budget(%{budget: nil} = assigns) do
    ~H"""
    <.section title="Budget">
      <p class="mb-3 text-muted">
        There is no budget for {DateRange.label(@range)}. A new one starts with the amounts from the last one, if you have one.
      </p>
      <button type="button" phx-click="create_budget" class="button-primary">Create budget</button>
    </.section>
    """
  end

  defp budget(assigns) do
    {over_or_close, within_budget} =
      assigns.budget.categories
      |> Enum.filter(&(not &1.is_yearly and Budgets.used?(&1)))
      |> Enum.split_with(&over_or_close_to_limit?/1)

    assigns =
      assign(assigns,
        over_or_close: Enum.sort_by(over_or_close, &urgency/1),
        within_budget_count: length(within_budget),
        has_uncategorized: Decimal.positive?(assigns.budget.uncategorized_spent)
      )

    ~H"""
    <.section title="Budget">
      <:actions>
        <.link
          navigate={~p"/budgets?#{%{month: Calendar.strftime(@range.from, "%Y-%m")}}"}
          class="accent-link"
        >Full budget</.link>
      </:actions>
      <table :if={@over_or_close != [] or @has_uncategorized} class="w-full sm:table-fixed">
        <.budget_columns />
        <tbody>
          <.budget_row
            :for={category <- @over_or_close}
            category={category}
            range_params={DateRange.to_params(@range)}
          />
          <tr :if={@has_uncategorized} class="clickable-row">
            <td class="py-1.5 pr-4" colspan="2">
              <.link
                navigate={uncategorized_path(@range)}
                class="row-link flex items-center gap-2.5"
              >
                <.category_icon />Uncategorized
              </.link>
            </td>
            <td class="text-right">{money(@budget.uncategorized_spent)}</td>
            <td></td>
            <td class="hidden md:table-cell lg:hidden xl:table-cell"></td>
          </tr>
        </tbody>
      </table>
      <p :if={@within_budget_count > 0} class="mt-2 text-muted">
        {cond do
          @over_or_close == [] -> "No category is over or close to its limit."
          @within_budget_count == 1 -> "1 other category is within budget."
          true -> "#{@within_budget_count} other categories are within budget."
        end}
      </p>
    </.section>
    """
  end

  attr :categories, :list, required: true
  attr :range, DateRange, required: true

  defp yearly_budgets(assigns) do
    ~H"""
    <.section title={"Budgets for all of #{@range.until.year}"}>
      <:actions>
        <span class="text-muted">{percent_of_year(@range.until)}% of the year has passed</span>
      </:actions>
      <table class="w-full sm:table-fixed">
        <.budget_columns />
        <tbody>
          <.budget_row
            :for={category <- @categories}
            category={category}
            range_params={%{by: "year", from: "#{@range.until.year}-01-01"}}
            mark={percent_of_year(@range.until)}
          />
        </tbody>
      </table>
    </.section>
    """
  end

  attr :category, :map, required: true
  attr :range_params, :map, required: true
  attr :mark, :any, default: nil

  defp budget_row(assigns) do
    ~H"""
    <tr class="clickable-row">
      <td class="py-1.5 pr-4">
        <.link
          navigate={~p"/categories/#{@category.id}?#{@range_params}"}
          class="row-link flex items-center gap-2.5"
        >
          <.category_icon name={@category.name} color={@category.color} />{@category.name}
        </.link>
      </td>
      <td class="w-1/4 pr-3 sm:pr-6"><.budget_bar category={@category} mark={@mark} /></td>
      <td class="text-right">{money(@category.spent)}</td>
      <td class={[
        "pl-3 text-right whitespace-nowrap",
        Decimal.negative?(@category.left) && "text-negative"
      ]}>
        {money(@category.left)}
      </td>
      <td class="hidden pl-3 text-right text-muted md:table-cell lg:hidden xl:table-cell">
        {money(@category.available)}
      </td>
    </tr>
    """
  end

  defp budget_columns(assigns) do
    ~H"""
    <thead>
      <tr class="text-muted">
        <th class="pb-1 text-left font-normal">Category</th>
        <th class="pb-1 text-left font-normal sm:w-1/4">Used</th>
        <th class="pb-1 text-right font-normal sm:w-28">Spent</th>
        <th class="pb-1 text-right font-normal sm:w-28">Left</th>
        <th class="hidden w-28 pb-1 text-right font-normal md:table-cell lg:hidden xl:table-cell">
          Budget
        </th>
      </tr>
    </thead>
    """
  end

  attr :warnings, :list, required: true
  attr :to_review, :list, required: true
  attr :shows_all_to_review, :boolean, required: true
  attr :chosen_category_ids, :map, required: true
  attr :categories, :list, required: true
  attr :categories_by_id, :map, required: true

  defp needs_attention(assigns) do
    ~H"""
    <details
      id="needs-attention"
      phx-mounted={JS.ignore_attributes("open")}
      class="rounded-md border border-edge"
    >
      <summary class="w-full px-3 py-2 before:order-1 before:ml-auto">
        {[
          @to_review != [] && "#{length(@to_review)} to review",
          @warnings != [] && "#{length(@warnings)} worth checking"
        ]
        |> Enum.filter(& &1)
        |> Enum.join(", ")}
      </summary>
      <div class="space-y-6 px-3 pt-2 pb-3">
        <.warnings :if={@warnings != []} warnings={@warnings} />
        <.review
          :if={@to_review != []}
          transactions={
            if(@shows_all_to_review, do: @to_review, else: Enum.take(@to_review, review_limit()))
          }
          all={@to_review}
          chosen_category_ids={@chosen_category_ids}
          categories={@categories}
          categories_by_id={@categories_by_id}
        />
      </div>
    </details>
    """
  end

  attr :warnings, :list, required: true

  defp warnings(assigns) do
    ~H"""
    <.section title="Worth checking">
      <ul id="warnings">
        <li :for={warning <- @warnings} class="clickable-row py-2">
          <button
            type="button"
            phx-click="edit_transaction"
            phx-value-id={warning.transaction.id}
            title={warning.transaction.name}
            class="row-link block max-w-full truncate"
          >{warning.transaction.short_name}</button>
          <div class="flex justify-between gap-3">
            <p class="text-muted">{warning_text(warning)}</p>
            <div class="relative z-1 flex shrink-0 gap-3">
              <button
                :if={warning.kind == "duplicate"}
                type="button"
                phx-click="exclude_duplicate"
                phx-value-id={warning.transaction.id}
                class="accent-link"
              >Exclude one</button>
              <button
                type="button"
                phx-click="dismiss_warning"
                phx-value-id={warning.transaction.id}
                phx-value-kind={warning.kind}
                aria-label={"Dismiss the warning about #{warning.transaction.name}"}
                class="button-link"
              >Dismiss</button>
            </div>
          </div>
        </li>
      </ul>
    </.section>
    """
  end

  attr :transactions, :list, required: true, doc: "the ones on screen"
  attr :all, :list, required: true
  attr :chosen_category_ids, :map, required: true, doc: "by transaction id, not saved yet"
  attr :categories, :list, required: true
  attr :categories_by_id, :map, required: true

  defp review(assigns) do
    without_category = Enum.count(assigns.all, &(&1.category_id == nil))

    rows =
      for transaction <- assigns.transactions do
        category_id =
          Map.get(assigns.chosen_category_ids, transaction.id, transaction.category_id || "")

        Map.put(transaction, :chosen_category_id, category_id)
      end

    assigns =
      assign(assigns,
        rows: rows,
        confirmable_count: Enum.count(rows, &(&1.chosen_category_id != "")),
        without_category: without_category,
        categorized: length(assigns.all) - without_category
      )

    ~H"""
    <.section title="To review">
      <:actions><.all_transactions_link /></:actions>
      <p class="-mt-2 mb-2 text-muted">
        {[
          @without_category > 0 && "#{@without_category} without a category",
          @categorized > 0 && "#{@categorized} categorized automatically"
        ]
        |> Enum.filter(& &1)
        |> Enum.join(", ")}
      </p>
      <form id="review" phx-change="choose_categories" phx-submit="confirm_categories">
        <ul>
          <li :for={row <- @rows} id={"review-#{row.id}"} class="clickable-row flex gap-3 py-2">
            <.category_icon {top_level_category(@categories_by_id, row.chosen_category_id)} />
            <div class="min-w-0 flex-1 max-sm:space-y-1.5 sm:flex sm:items-center sm:gap-6">
              <div class="min-w-0 flex-1"><.transaction_summary transaction={row} /></div>
              <div class="relative z-1 flex gap-2 sm:w-80">
                <.category_select
                  name={"category_ids[#{row.id}]"}
                  label={"Category for #{row.name}"}
                  empty_label="Choose category"
                  categories={@categories}
                  selected={row.chosen_category_id}
                />
                <button
                  name="transaction_id"
                  value={row.id}
                  disabled={row.chosen_category_id == ""}
                  aria-label={"Confirm #{row.name}"}
                  class="button-primary text-accent"
                >Confirm</button>
              </div>
            </div>
          </li>
        </ul>
        <button
          :if={length(@rows) < length(@all)}
          type="button"
          phx-click="show_all_to_review"
          class="accent-link w-full py-1.5"
        >Show all {length(@all)}</button>
        <button :if={@confirmable_count > 1} class="button-primary mt-2 max-sm:w-full">
          Confirm these {@confirmable_count} categories
        </button>
      </form>
    </.section>
    """
  end

  attr :transactions, :list, required: true

  defp recent_transactions(assigns) do
    ~H"""
    <.section title="Recent transactions">
      <:actions><.all_transactions_link /></:actions>
      <p class="-mt-2 mb-2 text-muted">Nothing left to review.</p>
      <ul>
        <li
          :for={transaction <- @transactions}
          class="clickable-row flex items-center gap-3 py-2"
        >
          <.category_icon
            name={
              if(TransactionEditing.transfer?(transaction),
                do: "Transfer",
                else: transaction.category_name
              )
            }
            color={transaction.category_color}
          />
          <div class="min-w-0 flex-1"><.transaction_summary transaction={transaction} /></div>
        </li>
      </ul>
    </.section>
    """
  end

  defp all_transactions_link(assigns) do
    ~H"""
    <.link navigate={~p"/transactions"} class="accent-link">All transactions</.link>
    """
  end

  attr :months, :list, required: true

  defp income_and_expenses(assigns) do
    assigns = assign(assigns, largest: largest_monthly_amount(assigns.months))

    ~H"""
    <.section title="Income and expenses">
      <:actions>
        <ul class="flex gap-4 text-xs text-muted" aria-hidden="true">
          <li class="flex items-center gap-1.5">
            <span class="size-2.5 rounded-xs bg-income"></span>Income
          </li>
          <li class="flex items-center gap-1.5">
            <span class="size-2.5 rounded-xs bg-expenses"></span>Expenses
          </li>
        </ul>
      </:actions>
      <ul class="grid auto-cols-fr grid-flow-col gap-1 text-center">
        <li :for={{row, index} <- Enum.with_index(@months)}>
          <div class="group relative flex h-28 gap-0.5 border-b border-line">
            <.bar_tooltip
              title={month(row.month)}
              class={
                cond do
                  index < 2 -> "left-0"
                  index >= length(@months) - 2 -> "right-0"
                  true -> "left-1/2 -translate-x-1/2"
                end
              }
              rows={[
                {"bg-income", "Income", money(row.income)},
                {"bg-expenses", "Expenses", money(row.expenses)}
              ]}
            />
            <.link
              :for={
                {path, label, amount, bar_class} <- [
                  {~p"/income?#{month_params(row.month)}", "income", row.income, "ml-auto bg-income"},
                  {~p"/spending?#{month_params(row.month)}", "expenses", row.expenses, "bg-expenses"}
                ]
              }
              navigate={path}
              aria-label={"#{month(row.month)} #{label}: #{money(amount)}"}
              class="flex flex-1 items-end hover:bg-raised"
            >
              <span
                class={["w-full max-w-5 rounded-t", bar_class]}
                style={"height: #{percent_of(amount, @largest)}%"}
              ></span>
            </.link>
          </div>
          <p class="mt-1 text-xs leading-5">
            {Calendar.strftime(row.month, "%b")}
          </p>
          <p class="h-4 text-xs text-muted">{if length(@months) <= 6, do: net(row)}</p>
        </li>
      </ul>
    </.section>
    """
  end

  defp month_params(month), do: %{by: "month", from: Date.to_iso8601(month)}

  attr :net_worth, Decimal, required: true
  attr :history, :list, required: true
  attr :period, :string, required: true
  attr :range, DateRange, required: true

  defp net_worth(assigns) do
    ~H"""
    <.section title="Net worth">
      <:actions>
        <.period_links selected={@period} path_for={&dashboard_path(&1, DateRange.to_params(@range))} />
      </:actions>
      <p class="text-2xl">{money(@net_worth)}</p>
      <p class="text-muted">
        {signed_money(change(@history))} since {short_date(hd(@history).date)}
      </p>
      <.line_chart
        id="net-worth-chart"
        label="Net worth over time"
        class="mt-5 h-28"
        lines={[%{points: Enum.map(@history, &balance_point/1), class: "text-investments"}]}
      />
      <.link navigate={~p"/accounts"} class="accent-link mt-3 inline-block">All accounts</.link>
    </.section>
    """
  end

  defp review_limit, do: @review_limit

  defp dashboard_path(period, range_params),
    do: ~p"/?#{Map.put(range_params, :period, period)}"

  # Nothing can be done about a category that spent exactly its budget, such as rent.
  defp over_or_close_to_limit?(category) do
    Decimal.negative?(category.left) or
      (Decimal.positive?(category.left) and
         Budgets.percent_used(category) >= @percent_used_when_close_to_limit)
  end

  # Over budget first, then the ones closest to their limit.
  defp urgency(category) do
    if Decimal.negative?(category.left),
      do: {0, Decimal.to_float(category.left)},
      else: {1, -Budgets.percent_used(category)}
  end

  defp top_level_category(categories_by_id, category_id) do
    case categories_by_id[category_id] do
      nil -> %{}
      %{parent_id: nil} = category -> Map.take(category, [:name, :color])
      %{parent_id: parent_id} -> Map.take(categories_by_id[parent_id], [:name, :color])
    end
  end

  defp total(rows, amount), do: Enum.reduce(rows, Decimal.new(0), &Decimal.add(amount.(&1), &2))

  defp change(history), do: Decimal.sub(List.last(history).value, hd(history).value)

  defp net(month) do
    difference = Decimal.sub(month.income, month.expenses)
    sign = if Decimal.positive?(difference), do: "+", else: ""
    sign <> money(difference, decimals: 0)
  end

  defp balance_point(%{date: date, value: value}),
    do: %{label: short_date(date), value: value, text: money(value)}

  defp largest_monthly_amount(months) do
    months |> Enum.flat_map(&[&1.income, &1.expenses]) |> Enum.reduce(&Decimal.max/2)
  end
end
