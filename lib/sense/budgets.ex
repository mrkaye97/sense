defmodule Sense.Budgets do
  @moduledoc """
  A monthly amount for each top-level category. What's left of a category that
  carries over is added to its next month's budget. Overspending isn't carried.

  A category can have an amount for the whole year instead. What it spends then only
  counts against a month once the year's amount is used up.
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
      yearly = user_id |> list_yearly(Date.end_of_month(month)) |> Map.new(&{&1.id, &1})

      categories =
        for category <- budget.categories do
          carried = Map.get(carried_over, category.id, @zero)
          spent = Map.get(spending, {month, category.id}, @zero)

          budgeted =
            if yearly[category.id],
              do: within_yearly_amount(spent, yearly[category.id]),
              else: category.budgeted

          available = Decimal.add(budgeted, carried)

          Map.merge(category, %{
            budgeted: budgeted,
            is_yearly: yearly[category.id] != nil,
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

  # The last money spent is what went over.
  defp within_yearly_amount(spent, yearly) do
    over = yearly.left |> Decimal.negate() |> Decimal.max(@zero)
    spent |> Decimal.sub(over) |> Decimal.max(@zero)
  end

  @doc """
  The categories with an amount for the year of this date, and what they spent of it from
  January 1st up to and including the date. Money back lowers it in any month.
  """
  def list_yearly(user_id, date) do
    spending =
      user_id
      |> Spending.totals_by_category(%{date | month: 1, day: 1}, date)
      |> Enum.group_by(& &1.top_level_category_id, & &1.total)

    yearly =
      Repo.rows!(
        """
        select c.id, c.name, c.color, y.amount as available
        from yearly_budgets y
        join categories c on c.id = y.category_id
        where y.user_id = $1 and y.year = $2 and c.parent_id is null
        order by y.amount desc, lower(c.name)
        """,
        [user_id, date.year]
      )

    for category <- yearly do
      spent =
        spending
        |> Map.get(category.id, [])
        |> Enum.reduce(@zero, &Decimal.add/2)
        |> Decimal.max(@zero)

      Map.merge(category, %{spent: spent, left: Decimal.sub(category.available, spent)})
    end
  end

  def set_yearly_amount(user_id, category_id, year, amount) do
    Repo.query!(
      """
      insert into yearly_budgets (category_id, user_id, year, amount)
      select id, user_id, $3, $4
      from categories
      where user_id = $1 and id = $2 and parent_id is null
      on conflict (category_id, year) do update set amount = excluded.amount
      """,
      [user_id, category_id, year, amount]
    )
  end

  @doc "The category goes back to its amounts for each month."
  def delete_yearly_amount(user_id, category_id, year) do
    Repo.query!(
      "delete from yearly_budgets where user_id = $1 and category_id = $2 and year = $3",
      [user_id, category_id, year]
    )
  end

  @doc "All budgets that are set up, newest first, without their categories."
  def list(user_id) do
    Repo.rows!(
      """
      select b.id, b.month, b.created_at, b.updated_at,
             coalesce(sum(bc.budgeted_spending) filter (
               where c.parent_id is null and y.category_id is null
             ), 0) as budgeted
      from budgets b
      left join budget_categories bc on bc.budget_id = b.id
      left join categories c on c.id = bc.category_id
      left join yearly_budgets y on y.category_id = c.id and y.year = extract(year from b.month)
      where b.user_id = $1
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

  @doc """
  Sets up a month with the amounts of the latest month before it. The first month of a
  year also copies that month's yearly amounts.
  """
  def create(user_id, month) do
    Repo.transact(fn ->
      Repo.query!(
        """
        insert into yearly_budgets (category_id, user_id, year, amount)
        select y.category_id, y.user_id, extract(year from $2::date), y.amount
        from yearly_budgets y
        join budgets previous on previous.id = (#{latest_budget_before_sql()})
        where y.user_id = $1
          and y.year = extract(year from previous.month)
          and not exists (
            select 1 from budgets b
            where b.user_id = $1 and extract(year from b.month) = extract(year from $2::date)
          )
        on conflict (category_id, year) do nothing
        """,
        [user_id, month]
      )

      Repo.query!(
        """
        insert into budgets (user_id, month, expected_income, created_at, updated_at)
        values ($1, $2, (select expected_income from budgets where id = (#{latest_budget_before_sql()})), now(), now())
        on conflict (user_id, month) do nothing
        """,
        [user_id, month]
      )

      Repo.query!(
        """
        insert into budget_categories (budget_id, user_id, category_id, budgeted_spending, rollover_enabled)
        select b.id, b.user_id, previous.category_id, previous.budgeted_spending, previous.rollover_enabled
        from budgets b
        join budget_categories previous on previous.budget_id = (#{latest_budget_before_sql()})
        where b.user_id = $1 and b.month = $2
        on conflict (budget_id, category_id) do nothing
        """,
        [user_id, month]
      )

      {:ok, nil}
    end)
  end

  def set_expected_income(budget_id, amount) do
    Repo.query!(
      "update budgets set expected_income = $2, updated_at = now() where id = $1",
      [
        budget_id,
        amount
      ]
    )
  end

  def set_amount(budget_id, category_id, amount) do
    Repo.query!(
      """
      insert into budget_categories (budget_id, user_id, category_id, budgeted_spending)
      select b.id, b.user_id, c.id, $3
      from budgets b
      join categories c on c.user_id = b.user_id
      where b.id = $1 and c.id = $2
      on conflict (budget_id, category_id) do update
      set budgeted_spending = excluded.budgeted_spending
      """,
      [budget_id, category_id, amount]
    )
  end

  @doc "Applies to this month and to later months that are already set up."
  def set_carries_over(budget_id, category_id, carries_over) do
    Repo.query!(
      """
      insert into budget_categories (budget_id, user_id, category_id, budgeted_spending, rollover_enabled)
      select later.id, later.user_id, $2, 0, $3
      from budgets b
      join budgets later on later.user_id = b.user_id and later.month >= b.month
      where b.id = $1
      on conflict (budget_id, category_id) do update
      set rollover_enabled = excluded.rollover_enabled
      """,
      [budget_id, category_id, carries_over]
    )
  end

  defp latest_budget_before_sql do
    """
    select id from budgets
    where user_id = $1 and month < $2
    order by month desc
    limit 1
    """
  end

  defp list_until(user_id, month) do
    """
    select b.id, b.month, b.expected_income,
           c.id as category_id, c.name, c.color,
           case when y.category_id is null then coalesce(bc.budgeted_spending, 0) else 0 end as budgeted,
           y.category_id is null and coalesce(bc.rollover_enabled, false) as carries_over
    from budgets b
    join categories c on c.user_id = b.user_id and c.parent_id is null
    left join budget_categories bc on bc.budget_id = b.id and bc.category_id = c.id
    left join yearly_budgets y on y.category_id = c.id and y.year = extract(year from b.month)
    where b.user_id = $1 and b.month <= $2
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
