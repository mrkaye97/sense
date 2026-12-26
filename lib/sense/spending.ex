defmodule Sense.Spending do
  @moduledoc """
  Income and expenses. Positive amounts are money out, negative amounts money in.
  """
  alias Sense.Repo

  # Leaves out money moved between accounts, one-time transactions, investment
  # contributions and retirement or health accounts.
  @pending_and_reportable_transactions """
  select t.id as transaction_id, t.category_id, t.date, t.amount,
         coalesce(c.parent_id, c.id) as top_level_category_id, c.name as category_name,
         t.pending
  from transactions t
  join accounts a on a.id = t.account_id
  left join categories c on c.id = t.category_id
  where a.user_id = $3::text::uuid
    and t.date between $1 and $2
    and not t.excluded
    and a.status = 'active'
    and t.kind not in ('funds_movement', 'cc_payment', 'one_time', 'investment_contribution')
    and coalesce(t.investment_activity_label not in ('Transfer', 'Sweep In', 'Sweep Out', 'Exchange'), true)
    and #{Sense.Accounts.not_retirement_or_health_account_sql()}
  """

  @reportable_transactions """
  select * from (#{@pending_and_reportable_transactions}) pending_and_reportable
  where not pending
  """

  @doc """
  Spending minus refunds, but at least zero, keyed by `{first_day_of_month, category_id}`.
  Uncategorized money in is income, not a refund.
  """
  def net_spending_by_month_and_category(user_id, from, to) do
    """
    with reportable_transactions as (#{@reportable_transactions})
    select date_trunc('month', date::timestamp)::date as month,
           top_level_category_id::text as category_id,
           greatest(sum(amount), 0) as total
    from reportable_transactions
    where top_level_category_id is not null or amount > 0
    group by 1, 2
    """
    |> Repo.rows!([from, to, user_id])
    |> Map.new(&{{&1.month, &1.category_id}, &1.total})
  end

  @doc """
  Total spent from the first date up to and including each day. Refunds are
  subtracted like in `net_spending_by_month_and_category/3`, so the last day of
  a month adds up to the same total. With a category, only counts that one and its
  subcategories.
  """
  def cumulative_daily_spending(user_id, from, to, category_id \\ nil) do
    Repo.rows!(
      """
      with reportable_transactions as (#{@reportable_transactions}),
      daily_totals as (
        select date, top_level_category_id, sum(amount) as total
        from reportable_transactions
        where (top_level_category_id is not null or amount > 0)
          and ($4::text is null or $4 in (category_id::text, top_level_category_id::text))
        group by 1, 2
      ),
      running_totals as (
        select day::date as date,
               sum(daily.total) over (partition by category.id order by day) as total
        from generate_series($1::date::timestamp, $2::date::timestamp, interval '1 day') as day
        cross join (select distinct top_level_category_id as id from daily_totals) category
        left join daily_totals daily
          on daily.date = day and daily.top_level_category_id is not distinct from category.id
      )
      select day::date as date, coalesce(sum(greatest(total, 0)), 0) as total
      from generate_series($1::date::timestamp, $2::date::timestamp, interval '1 day') as day
      left join running_totals on running_totals.date = day
      group by day
      order by day
      """,
      [from, to, user_id, category_id]
    )
  end

  @doc """
  Spending minus refunds of a category and its subcategories, but at least zero, keyed by
  the first day of each month.
  """
  def net_spending_by_month(user_id, category_id, from, to) do
    """
    with reportable_transactions as (#{@reportable_transactions})
    select date_trunc('month', date::timestamp)::date as month, greatest(sum(amount), 0) as total
    from reportable_transactions
    where $4 in (category_id::text, top_level_category_id::text)
    group by 1
    """
    |> Repo.rows!([from, to, user_id, category_id])
    |> Map.new(&{&1.month, &1.total})
  end

  def pending_spending(user_id, from, to) do
    [%{total: total}] =
      Repo.rows!(
        """
        select coalesce(sum(amount), 0) as total
        from (#{@pending_and_reportable_transactions}) pending_and_reportable
        where pending and amount > 0
        """,
        [from, to, user_id]
      )

    total
  end

  @doc """
  Transactions without a category, and those where the classifier chose the
  category and nobody confirmed it.
  """
  def list_transactions_to_review(user_id, from, to) do
    Repo.rows!(
      """
      with reportable_transactions as (#{@reportable_transactions})
      select t.id::text, t.date, t.name, t.amount, a.name as account_name, r.category_id::text
      from reportable_transactions r
      join transactions t on t.id = r.transaction_id
      join accounts a on a.id = t.account_id
      where r.category_id is null
         or (t.category_set_by = 'bayes' and 'category_id' <> all(t.edited_fields))
      order by t.date desc, t.created_at desc, t.id desc
      """,
      [from, to, user_id]
    )
  end

  @doc """
  A category with more refunds than spending counts as income. Uncategorized
  money in is income, not a refund.
  """
  def monthly_income_and_expenses(user_id, from, to) do
    Repo.rows!(
      """
      with reportable_transactions as (#{@reportable_transactions}),
      category_totals as (
        select date_trunc('month', date::timestamp) as month, sum(amount) as total
        from reportable_transactions
        group by 1, top_level_category_id, top_level_category_id is null and amount < 0
      )
      select month::date as month,
             coalesce(-sum(total) filter (where total < 0), 0) as income,
             coalesce(sum(total) filter (where total > 0), 0) as expenses
      from generate_series(date_trunc('month', $1::date::timestamp), $2::date::timestamp, interval '1 month') as month
      left join category_totals using (month)
      group by month
      order by month
      """,
      [from, to, user_id]
    )
  end

  @doc """
  What went in or out of each category. Money in is negative. Uncategorized money
  in and out are two rows, because uncategorized money in is income, not a refund.
  """
  def totals_by_category(user_id, from, to) do
    Repo.rows!(
      """
      with reportable_transactions as (#{@reportable_transactions})
      select category_id::text, top_level_category_id::text, sum(amount) as total
      from reportable_transactions
      group by category_id, top_level_category_id, category_id is null and amount < 0
      """,
      [from, to, user_id]
    )
  end

  @doc """
  Income and spending over twelve months for the retirement plan. Income is the
  median month times twelve, without family gifts. Money back in a spending
  category lowers spending.
  """
  def yearly_income_and_spending(user_id, from, to) do
    [totals] =
      Repo.rows!(
        """
        with reportable_transactions as (#{@reportable_transactions}),
        classified as (
          select date_trunc('month', r.date::timestamp) as month, r.amount, r.category_name,
                 case when c.id is null then r.amount < 0 else c.name = 'Income' end as is_income
          from reportable_transactions r
          left join categories c on c.id = r.top_level_category_id
        ),
        monthly_income as (
          select -sum(amount) as income
          from classified
          where is_income and category_name is distinct from 'Family gifts'
          group by month
          having sum(amount) < 0
        )
        select coalesce((select percentile_cont(0.5) within group (order by income) from monthly_income) * 12, 0) as income,
               coalesce(sum(amount) filter (where not is_income), 0) as spending
        from classified
        """,
        [from, to, user_id]
      )

    totals
  end
end
