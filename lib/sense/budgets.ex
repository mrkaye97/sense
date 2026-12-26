defmodule Sense.Budgets do
  @moduledoc """
  A monthly amount for each top-level category. What's left of a category that
  carries over is added to its next month's budget. Overspending isn't carried.
  """

  alias Sense.{Repo, Spending}

  @zero Decimal.new(0)

  @doc "The month's budget, or nil when it hasn't been set up."
  def get(user_id, month) do
    budgets = list_until(user_id, month)

    if budgets != [] and List.last(budgets).month == month do
      spending =
        Spending.net_spending_by_month_and_category(
          user_id,
          hd(budgets).month,
          Date.end_of_month(month)
        )

      budget = List.last(budgets)
      carried_over = carried_over(budgets, spending)

      categories =
        for category <- budget.categories do
          carried = Map.get(carried_over, category.id, @zero)
          spent = Map.get(spending, {month, category.id}, @zero)
          available = Decimal.add(category.budgeted, carried)

          Map.merge(category, %{
            carried_over: carried,
            spent: spent,
            available: available,
            left: Decimal.sub(available, spent)
          })
        end

      %{
        id: budget.id,
        month: month,
        expected_income: budget.expected_income,
        categories: categories,
        uncategorized_spent: Map.get(spending, {month, nil}, @zero)
      }
    end
  end

  @doc "All budgets that are set up, newest first, without their categories."
  def list(user_id) do
    Repo.rows!(
      """
      select b.id::text, b.month, b.created_at, b.updated_at,
             coalesce(sum(bc.budgeted_spending) filter (where c.parent_id is null), 0) as budgeted
      from budgets b
      left join budget_categories bc on bc.budget_id = b.id
      left join categories c on c.id = bc.category_id
      where b.user_id = $1::text::uuid
      group by b.id
      order by b.month desc
      """,
      [user_id]
    )
  end

  def totals(budget) do
    spent = Decimal.add(sum(budget.categories, :spent), budget.uncategorized_spent)
    budgeted = sum(budget.categories, :available)
    %{spent: spent, budgeted: budgeted, left: Decimal.sub(budgeted, spent)}
  end

  defp sum(categories, field), do: Enum.reduce(categories, @zero, &Decimal.add(&1[field], &2))

  def used?(category) do
    Enum.any?([category.budgeted, category.carried_over, category.spent], &Decimal.positive?/1)
  end

  def percent_used(category) do
    cond do
      Decimal.positive?(category.available) ->
        category.spent
        |> Decimal.div(category.available)
        |> Decimal.mult(100)
        |> Decimal.min(100)
        |> Decimal.to_float()

      Decimal.positive?(category.spent) ->
        100

      true ->
        0
    end
  end

  @doc """
  What each category brings into the last month, given the months in order.
  """
  def carried_over(budgets, spending) do
    Enum.reduce(budgets, {%{}, %{}}, fn budget, {_, left_from_previous} ->
      carried =
        for category <- budget.categories, category.carries_over, into: %{} do
          {category.id, Map.get(left_from_previous, category.id, @zero)}
        end

      left =
        for {category_id, amount} <- carried, into: %{} do
          budgeted = Enum.find(budget.categories, &(&1.id == category_id)).budgeted
          spent = Map.get(spending, {budget.month, category_id}, @zero)

          {category_id,
           budgeted |> Decimal.add(amount) |> Decimal.sub(spent) |> Decimal.max(@zero)}
        end

      {carried, left}
    end)
    |> elem(0)
  end

  @doc "Sets up a month with the amounts of the latest month before it."
  def create(user_id, month) do
    Repo.transact(fn ->
      Repo.query!(
        """
        insert into budgets (user_id, month, expected_income, created_at, updated_at)
        values ($1::text::uuid, $2, (select expected_income from budgets where id = (#{latest_budget_before_sql()})), now(), now())
        on conflict (user_id, month) do nothing
        """,
        [user_id, month]
      )

      Repo.query!(
        """
        insert into budget_categories (budget_id, category_id, budgeted_spending, rollover_enabled, created_at, updated_at)
        select b.id, previous.category_id, previous.budgeted_spending, previous.rollover_enabled, now(), now()
        from budgets b
        join budget_categories previous on previous.budget_id = (#{latest_budget_before_sql()})
        where b.user_id = $1::text::uuid and b.month = $2
        on conflict (budget_id, category_id) do nothing
        """,
        [user_id, month]
      )

      {:ok, nil}
    end)
  end

  def set_expected_income(budget_id, amount) do
    Repo.query!(
      "update budgets set expected_income = $2, updated_at = now() where id = $1::text::uuid",
      [
        budget_id,
        amount
      ]
    )
  end

  def set_amount(budget_id, category_id, amount) do
    Repo.query!(
      """
      insert into budget_categories (budget_id, category_id, budgeted_spending, created_at, updated_at)
      select b.id, c.id, $3, now(), now()
      from budgets b
      join categories c on c.user_id = b.user_id
      where b.id = $1::text::uuid and c.id = $2::text::uuid
      on conflict (budget_id, category_id) do update
      set budgeted_spending = excluded.budgeted_spending, updated_at = now()
      """,
      [budget_id, category_id, amount]
    )
  end

  @doc "Applies to this month and to later months that are already set up."
  def set_carries_over(budget_id, category_id, carries_over) do
    Repo.query!(
      """
      insert into budget_categories (budget_id, category_id, budgeted_spending, rollover_enabled, created_at, updated_at)
      select later.id, $2::text::uuid, 0, $3, now(), now()
      from budgets b
      join budgets later on later.user_id = b.user_id and later.month >= b.month
      where b.id = $1::text::uuid
      on conflict (budget_id, category_id) do update
      set rollover_enabled = excluded.rollover_enabled, updated_at = now()
      """,
      [budget_id, category_id, carries_over]
    )
  end

  defp latest_budget_before_sql do
    """
    select id from budgets
    where user_id = $1::text::uuid and month < $2
    order by month desc
    limit 1
    """
  end

  defp list_until(user_id, month) do
    """
    select b.id::text, b.month, b.expected_income,
           c.id::text as category_id, c.name, c.color,
           coalesce(bc.budgeted_spending, 0) as budgeted, coalesce(bc.rollover_enabled, false) as carries_over
    from budgets b
    join categories c on c.user_id = b.user_id and c.parent_id is null
    left join budget_categories bc on bc.budget_id = b.id and bc.category_id = c.id
    where b.user_id = $1::text::uuid and b.month <= $2
    order by b.month, coalesce(bc.budgeted_spending, 0) desc, lower(c.name)
    """
    |> Repo.rows!([user_id, month])
    |> Enum.chunk_by(& &1.month)
    |> Enum.map(fn [first | _] = rows ->
      %{
        id: first.id,
        month: first.month,
        expected_income: first.expected_income,
        categories:
          for(
            row <- rows,
            do:
              row
              |> Map.take([:name, :color, :budgeted, :carries_over])
              |> Map.put(:id, row.category_id)
          )
      }
    end)
  end
end
