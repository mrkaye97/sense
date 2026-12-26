defmodule SenseWeb.Api.BudgetsController do
  use SenseWeb, :controller

  import SenseWeb.Api.Response

  alias Sense.{Budgets, Spending, Today}

  def index(conn, params) do
    from = date(params["start_date"])
    to = date(params["end_date"])
    today = Today.date(conn.assigns.user_id)

    budgets =
      for budget <- Budgets.list(conn.assigns.user_id),
          from == nil or not Date.before?(budget.month, from),
          to == nil or not Date.after?(Date.end_of_month(budget.month), to),
          do: summary(budget, today)

    json(conn, %{budgets: budgets, pagination: single_page(budgets)})
  end

  def show(conn, %{"id" => id}) do
    with_budget(conn, id, fn budget ->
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
        |> Map.merge(summary(budget, Today.date(user_id)))
      )
    end)
  end

  def categories(conn, %{"budget_id" => id}) do
    with_budget(conn, id, fn budget ->
      categories =
        budget.categories |> Enum.sort_by(& &1.name) |> Enum.map(&category_fields(budget, &1))

      json(conn, %{budget_categories: categories, pagination: single_page(categories)})
    end)
  end

  def category(conn, %{"id" => id}) do
    [budget_id | category_id] = String.split(id, ".", parts: 2)

    with_budget(conn, budget_id, fn budget ->
      case Enum.find(budget.categories, &([&1.id] == category_id)) do
        nil -> not_found(conn)
        category -> json(conn, category_fields(budget, category))
      end
    end)
  end

  defp with_budget(conn, id, respond) do
    user_id = conn.assigns.user_id

    case Enum.find(Budgets.list(user_id), &(&1.id == id)) do
      nil -> not_found(conn)
      %{month: month} -> respond.(Budgets.get(user_id, month))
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
      current: budget.month == Date.beginning_of_month(today)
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
      id: "#{budget.id}.#{category.id}",
      budget_id: budget.id,
      currency: "USD",
      subcategory: false,
      inherits_parent_budget: false,
      rollover_enabled: category.carries_over,
      category: %{id: category.id, name: category.name, color: category.color}
    })
  end

  defp amounts(fields) do
    for {name, amount} <- fields,
        amount != nil,
        {key, value} <- [{"#{name}", money(amount)}, {"#{name}_cents", cents(amount)}],
        into: %{},
        do: {key, value}
  end

  defp date(text) do
    case Date.from_iso8601(text || "") do
      {:ok, date} -> date
      {:error, _} -> nil
    end
  end
end
