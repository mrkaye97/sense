defmodule SenseWeb.BudgetsLive do
  use SenseWeb, :live_view

  import SenseWeb.CategoryIcon

  alias Sense.{BalanceHistory, Budgets, Categories, Spending, Today, TransactionEditing}
  alias SenseWeb.{CategoryModal, DateRange}

  def handle_params(params, _uri, socket) do
    today = Today.date(socket.assigns.user_id)

    month =
      case Date.from_iso8601("#{params["month"]}-01") do
        {:ok, date} -> date
        {:error, _} -> Date.beginning_of_month(today)
      end

    {:noreply,
     socket
     |> assign(
       page_title: "Budget",
       month: month,
       month_options: month_options(socket.assigns.user_id, month, today),
       today: today,
       error: nil,
       editing_category_id: nil
     )
     |> load()}
  end

  def handle_event("choose_first_day", %{"from" => first_day}, socket) do
    {:noreply, push_patch(socket, to: month_path(Date.from_iso8601!(first_day)))}
  end

  def handle_event("create", _params, socket) do
    Budgets.create(socket.assigns.user_id, socket.assigns.month)
    {:noreply, load(socket)}
  end

  def handle_event("set_amount", %{"category_id" => category_id, "amount" => amount}, socket) do
    {:noreply,
     save_amount(socket, amount, &Budgets.set_amount(socket.assigns.budget.id, category_id, &1))}
  end

  def handle_event("add_yearly", %{"category_id" => category_id}, socket) do
    %{user_id: user_id, month: month, budget: budget} = socket.assigns
    category = Enum.find(budget.categories, &(&1.id == category_id))

    Budgets.set_yearly_amount(
      user_id,
      category_id,
      month.year,
      Decimal.mult(category.budgeted, 12)
    )

    {:noreply, load(socket)}
  end

  def handle_event("set_yearly_amount", %{"category_id" => id, "amount" => amount}, socket) do
    %{user_id: user_id, month: month} = socket.assigns

    {:noreply,
     save_amount(socket, amount, &Budgets.set_yearly_amount(user_id, id, month.year, &1))}
  end

  def handle_event("delete_yearly", %{"id" => category_id}, socket) do
    Budgets.delete_yearly_amount(socket.assigns.user_id, category_id, socket.assigns.month.year)
    {:noreply, load(socket)}
  end

  def handle_event("set_expected_income", %{"amount" => amount}, socket) do
    {:noreply,
     save_amount(socket, amount, &Budgets.set_expected_income(socket.assigns.budget.id, &1))}
  end

  def handle_event("toggle_carries_over", %{"id" => category_id}, socket) do
    budget = socket.assigns.budget
    category = Enum.find(budget.categories, &(&1.id == category_id))
    Budgets.set_carries_over(budget.id, category_id, not category.carries_over)
    {:noreply, load(socket)}
  end

  def handle_event("edit_category", %{"id" => id}, socket) do
    {:noreply, assign(socket, editing_category_id: id)}
  end

  def handle_info({CategoryModal, :closed}, socket) do
    {:noreply, assign(socket, editing_category_id: nil)}
  end

  def handle_info({CategoryModal, :saved}, socket) do
    {:noreply, socket |> assign(editing_category_id: nil) |> load()}
  end

  defp save_amount(socket, text, save) do
    with {:ok, amount} <- TransactionEditing.parse_amount(if(text == "", do: "0", else: text)),
         false <- Decimal.negative?(amount) do
      save.(amount)
      socket |> assign(error: nil) |> load()
    else
      _ -> assign(socket, error: "Enter an amount of zero or more.")
    end
  end

  defp load(socket) do
    %{user_id: user_id, month: month} = socket.assigns
    budget = Budgets.get(user_id, month)
    month_end = Date.end_of_month(month)

    [%{income: income}] =
      Spending.monthly_income_and_expenses(user_id, month, month_end)

    socket
    |> assign(
      budget: budget,
      income: income,
      categories: Categories.list(user_id),
      yearly: Budgets.list_yearly(user_id, month_end),
      last_day_counted: Enum.min([month_end, socket.assigns.today], Date),
      monthly_categories: if(budget, do: Enum.reject(budget.categories, & &1.is_yearly), else: [])
    )
    |> assign(if(budget, do: Budgets.totals(budget), else: %{}))
  end

  # Later months can be set up ahead of time.
  defp month_options(user_id, month, today) do
    first_date = Enum.min([BalanceHistory.first_date(user_id) || today, month], Date)
    last_date = Enum.max([Date.shift(today, month: 3), month], Date)
    DateRange.options("month", first_date, last_date)
  end

  defp month_path(month), do: ~p"/budgets?#{%{month: Calendar.strftime(month, "%Y-%m")}}"

  defp transactions_path(month, category_id) do
    ~p"/transactions?#{%{category_id: category_id, from: Date.to_iso8601(month), to: Date.to_iso8601(Date.end_of_month(month))}}"
  end

  def render(assigns) do
    ~H"""
    <Layouts.app current_page={:budgets}>
      <.page_header title={month(@month)}>
        <.error_message message={@error} />
        <:actions>
          <.date_range_select
            id="budget-month"
            label="Month"
            options={@month_options}
            selected={@month}
          />
          <button type="button" phx-click="edit_category" phx-value-id="new" class="button">New category</button>
        </:actions>
      </.page_header>

      <div :if={@budget == nil}>
        <p class="mb-3 text-muted">
          There is no budget for {month(@month)}. A new one starts with the amounts from the last one, if you have one.
        </p>
        <button type="button" phx-click="create" class="button-primary">Create budget</button>
      </div>

      <div :if={@budget}>
        <dl class="mb-7 flex flex-wrap gap-x-8 gap-y-4">
          <.figure label="Spent" value={money(@spent)}>of {money(@budgeted)}</.figure>
          <.figure
            label="Left in budget"
            value={money(@left)}
            class={Decimal.negative?(@left) && "text-negative"}
          >
            <span :if={Date.beginning_of_month(@today) == @month}>
              {days_to_go(Date.diff(Date.end_of_month(@month), @today) + 1)}
            </span>
          </.figure>
          <.figure label="Income" value={money(@income)}>
            <form
              id="expected-income"
              phx-change="set_expected_income"
              phx-submit="set_expected_income"
              class="flex items-center gap-1.5"
            >
              of
              <.amount_input
                id="expected-income-amount"
                label="Expected income"
                amount={@budget.expected_income || 0}
                class="w-20"
              /> expected
            </form>
          </.figure>
        </dl>

        <table class="w-full">
          <thead>
            <tr class="text-muted">
              <th class="text-left pb-1 font-normal">Category</th>
              <th class="hidden text-left pb-1 font-normal sm:table-cell">
                Used
              </th>
              <th class="text-right pb-1 font-normal">Budget</th>
              <th class="hidden text-right pb-1 font-normal sm:table-cell">Carried over</th>
              <th class="text-right pb-1 font-normal">Spent</th>
              <th class="text-right pb-1 font-normal">Left</th>
              <th><span class="sr-only">Edit</span></th>
            </tr>
          </thead>
          <tbody>
            <.category_row
              :for={category <- Enum.filter(@monthly_categories, &Budgets.used?/1)}
              category={category}
              month={@month}
            />
            <tr :if={Decimal.positive?(@budget.uncategorized_spent)}>
              <td class="py-1.5">
                <.link
                  navigate={transactions_path(@month, "uncategorized")}
                  class="inline-flex items-center gap-2.5 hover:underline"
                ><.category_icon />Uncategorized</.link>
              </td>
              <td class="hidden sm:table-cell"></td>
              <td></td>
              <td class="hidden sm:table-cell"></td>
              <td class="text-right">{money(@budget.uncategorized_spent)}</td>
              <td></td>
              <td></td>
            </tr>
          </tbody>
        </table>

        <details :if={not Enum.all?(@monthly_categories, &Budgets.used?/1)} class="mt-4">
          <summary class="button-link">Categories without a budget</summary>
          <table class="mt-1 w-full">
            <tbody>
              <.category_row
                :for={category <- Enum.reject(@monthly_categories, &Budgets.used?/1)}
                category={category}
                month={@month}
              />
            </tbody>
          </table>
        </details>

        <.yearly_budgets
          year={@month.year}
          yearly={@yearly}
          last_day_counted={@last_day_counted}
          monthly_categories={@monthly_categories}
        />
      </div>
      <.live_component
        :if={@editing_category_id}
        module={CategoryModal}
        id="category-modal"
        user_id={@user_id}
        category_id={@editing_category_id}
        categories={@categories}
      />
    </Layouts.app>
    """
  end

  attr :year, :integer, required: true
  attr :yearly, :list, required: true
  attr :last_day_counted, Date, required: true
  attr :monthly_categories, :list, required: true

  defp yearly_budgets(assigns) do
    ~H"""
    <.section title={"Budgets for all of #{@year}"} class="mt-9">
      <:actions>
        <form id="add-yearly" phx-change="add_yearly">
          <select name="category_id" aria-label="Add a yearly budget" class="field w-52">
            <option value="">Add a category</option>
            <option
              :for={category <- Enum.sort_by(@monthly_categories, & &1.name)}
              :if={category.name != "Income"}
              value={category.id}
            >
              {category.name}
            </option>
          </select>
        </form>
      </:actions>
      <p class="mb-2 max-w-prose text-muted">
        For uneven spending, such as travel. These categories only count against a month's budget once the year's amount is used up.
      </p>
      <table :if={@yearly != []} id="yearly-budgets" class="w-full">
        <thead>
          <tr class="text-muted">
            <th class="pb-1 text-left font-normal">Category</th>
            <th class="hidden pb-1 text-left font-normal sm:table-cell">
              Used, with {percent_of_year(@last_day_counted)}% of the year passed
            </th>
            <th class="pb-1 text-right font-normal">Budget</th>
            <th class="pb-1 text-right font-normal">Spent</th>
            <th class="pb-1 text-right font-normal">Left</th>
            <th><span class="sr-only">Remove</span></th>
          </tr>
        </thead>
        <tbody>
          <tr :for={category <- @yearly}>
            <td class="py-1.5 pr-1 sm:pr-3">
              <.link
                navigate={~p"/categories/#{category.id}?#{%{by: "year", from: "#{@year}-01-01"}}"}
                class="hover:underline"
              >
                <.category name={category.name} color={category.color} />
              </.link>
            </td>
            <td class="hidden w-1/4 pr-6 sm:table-cell">
              <.budget_bar category={category} mark={percent_of_year(@last_day_counted)} />
            </td>
            <td class="py-0.5 text-right">
              <form
                id={"yearly-budget-#{category.id}"}
                phx-change="set_yearly_amount"
                phx-submit="set_yearly_amount"
              >
                <input type="hidden" name="category_id" value={category.id} />
                <.amount_input
                  id={"yearly-amount-#{category.id}"}
                  label={"Budget for #{category.name} in #{@year}"}
                  amount={category.available}
                />
              </form>
            </td>
            <td class="pl-1 text-right whitespace-nowrap sm:pl-3">{money(category.spent)}</td>
            <td class={[
              "pl-1 text-right whitespace-nowrap sm:pl-3",
              Decimal.negative?(category.left) && "text-negative"
            ]}>
              {money(category.left)}
            </td>
            <td class="pl-1 text-right sm:pl-6">
              <button
                type="button"
                phx-click="delete_yearly"
                phx-value-id={category.id}
                aria-label={"Budget #{category.name} by month"}
                class="button-link"
              >Remove</button>
            </td>
          </tr>
        </tbody>
      </table>
    </.section>
    """
  end

  attr :category, :map, required: true
  attr :month, :any, required: true

  defp category_row(assigns) do
    ~H"""
    <tr>
      <td class="py-1.5 pr-1 sm:pr-3">
        <.link navigate={transactions_path(@month, @category.id)} class="hover:underline">
          <.category name={@category.name} color={@category.color} />
        </.link>
      </td>
      <td class="hidden w-1/4 pr-6 sm:table-cell">
        <.budget_bar category={@category} />
      </td>
      <td class="py-0.5 text-right">
        <form id={"budget-#{@category.id}"} phx-change="set_amount" phx-submit="set_amount">
          <input type="hidden" name="category_id" value={@category.id} />
          <.amount_input
            id={"budget-amount-#{@category.id}"}
            label={"Budget for #{@category.name}"}
            amount={@category.budgeted}
          />
        </form>
      </td>
      <td class="hidden text-right sm:table-cell">
        <label class="inline-flex items-center gap-1.5 align-middle">
          <span :if={@category.carries_over}>{money(@category.carried_over)}</span>
          <input
            type="checkbox"
            id={"carries-over-#{@category.id}"}
            checked={@category.carries_over}
            phx-click="toggle_carries_over"
            phx-value-id={@category.id}
            aria-label={"Carry over what's left of #{@category.name}"}
          />
        </label>
      </td>
      <td class="pl-1 text-right whitespace-nowrap sm:pl-3">{money(@category.spent)}</td>
      <td class={[
        "pl-1 text-right whitespace-nowrap sm:pl-3",
        Decimal.negative?(@category.left) && "text-negative"
      ]}>
        {money(@category.left)}
      </td>
      <td class="pl-1 text-right sm:pl-6">
        <button
          type="button"
          phx-click="edit_category"
          phx-value-id={@category.id}
          aria-label={"Edit #{@category.name}"}
          title={"Edit #{@category.name}"}
          class="button-link py-1 align-middle"
        ><svg
          viewBox="0 0 24 24"
          class="size-4 fill-none stroke-current stroke-[1.8]"
          stroke-linecap="round"
          stroke-linejoin="round"
          aria-hidden="true"
        ><path d="M4 20l1-4L16.5 4.5l3 3L8 19z" /></svg></button>
      </td>
    </tr>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :amount, :any, required: true
  attr :class, :string, default: "w-14 sm:w-20"

  defp amount_input(assigns) do
    ~H"""
    <input
      id={@id}
      name="amount"
      value={
        @amount
        |> Decimal.new()
        |> Decimal.round(2)
        |> Decimal.normalize()
        |> Decimal.to_string(:normal)
      }
      inputmode="decimal"
      phx-debounce="blur"
      aria-label={@label}
      class={["field text-right", @class]}
    />
    """
  end
end
