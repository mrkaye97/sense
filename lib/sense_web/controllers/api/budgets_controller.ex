defmodule SenseWeb.Api.BudgetsController do
  use SenseWeb, :controller

  import SenseWeb.Api.Response

  alias Sense.{Budgets, Categories, DerivedId, Spending, Today}

  def index(conn, params) do
    from = date(params["start_date"])
    to = date(params["end_date"])
    today = Today.date(conn.assigns.user_id)

    budgets =
      for budget <- Budgets.list(conn.assigns.user_id),
          from == nil or not Date.before?(budget.month, from),
          to == nil or not Date.after?(Date.end_of_month(budget.month), to),
          do: summary(budget, today)

    {budgets, pagination} = page(budgets, params)
    json(conn, %{budgets: budgets, pagination: pagination})
  end

  def show(conn, %{"id" => id}) do
    with_budget(conn, id, fn summary, budget ->
      user_id = conn.assigns.user_id
      month_end = Date.end_of_month(budget.month)
      [%{income: income}] = Spending.monthly_income_and_expenses(user_id, budget.month, month_end)
      totals = Budgets.totals(budget)

      json(
        conn,
        [
          budgeted_spending: totals.budgeted,
          actual_spending: totals.spent,
          available_to_spend: totals.left,
          expected_income: budget.expected_income,
          actual_income: income
        ]
        |> amounts()
        |> Map.merge(summary(summary, Today.date(user_id)))
      )
    end)
  end

  def categories(conn, %{"budget_id" => id} = params) do
    with_budget(conn, id, fn _summary, budget ->
      {categories, pagination} = budget.categories |> Enum.sort_by(& &1.name) |> page(params)

      json(conn, %{
        budget_categories: Enum.map(categories, &category_fields(budget, &1)),
        pagination: pagination
      })
    end)
  end

  def category(conn, %{"id" => id}) do
    user_id = conn.assigns.user_id

    ids =
      for budget <- Budgets.list(user_id),
          %{parent_id: nil} = category <- Categories.list(user_id),
          budget_category_id(budget, category) == id,
          do: {budget.month, category.id}

    case ids do
      [] ->
        not_found(conn)

      [{month, category_id}] ->
        budget = Budgets.get(user_id, month)
        category = Enum.find(budget.categories, &(&1.id == category_id))
        json(conn, category_fields(budget, category))
    end
  end

  # A category without an amount has no row in the database, so there is no stored id.
  defp budget_category_id(budget, category), do: DerivedId.from([budget.id, category.id])

  defp with_budget(conn, id, respond) do
    user_id = conn.assigns.user_id

    case Enum.find(Budgets.list(user_id), &(&1.id == id)) do
      nil -> not_found(conn)
      summary -> respond.(summary, Budgets.get(user_id, summary.month))
    end
  end

  defp summary(budget, today) do
    %{
      id: budget.id,
      start_date: budget.month,
      end_date: Date.end_of_month(budget.month),
      name: SenseWeb.Format.month(budget.month),
      currency: "USD",
      initialized: true,
      current: budget.month == Date.beginning_of_month(today),
      allocated_spending: money(budget.budgeted),
      allocated_spending_cents: cents(budget.budgeted),
      created_at: timestamp(budget.created_at),
      updated_at: timestamp(budget.updated_at)
    }
  end

  defp category_fields(budget, category) do
    [
      budgeted_spending: category.budgeted,
      display_budgeted_spending: category.budgeted,
      rolled_over_amount: category.carried_over,
      actual_spending: category.spent,
      available_to_spend: category.left
    ]
    |> amounts()
    |> Map.merge(%{
      id: budget_category_id(budget, category),
      budget_id: budget.id,
      currency: "USD",
      subcategory: false,
      inherits_parent_budget: false,
      rollover_enabled: category.carries_over,
      category: %{
        id: category.id,
        name: category.name,
        color: category.color,
        lucide_icon: category_icon(),
        parent_id: nil
      }
    })
  end

  defp amounts(fields) do
    for {name, amount} <- fields,
        amount != nil,
        {key, value} <- [{"#{name}", money(amount)}, {"#{name}_cents", cents(amount)}],
        into: %{},
        do: {key, value}
  end
end
