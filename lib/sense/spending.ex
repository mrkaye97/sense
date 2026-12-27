defmodule Sense.Spending do
  @moduledoc """
  Income and expenses. Positive amounts are money out, negative amounts money in.
  """
  alias Sense.Repo

  # Leaves out money moved between accounts, one-time transactions, investment
  # contributions and retirement or health accounts. Money that pays back a purchase
  # counts on the date and in the category of the purchase, and is left out when the
  # purchase is. A purchase that's split is excluded, but its parts still count.
  @pending_and_reportable_transactions """
  select t.id as transaction_id, c.id as category_id, coalesce(purchase.date, t.date) as date,
         t.amount, coalesce(purchase.id, t.id) as purchase_id,
         coalesce(c.parent_id, c.id) as top_level_category_id, c.name as category_name,
         t.pending
  from transactions t
  join accounts a on a.id = t.account_id
  left join transactions purchase on purchase.id = t.repaid_purchase_id
  left join categories c
    on c.id = case when purchase.id is null then t.category_id else purchase.category_id end
  where t.user_id = $3
    and coalesce(purchase.date, t.date) between $1 and $2
    and (purchase.id is null
         or purchase.kind <> 'one_time'
            and (not purchase.excluded
                 or exists (select 1 from transactions part where part.split_from_id = purchase.id)))
    and not t.excluded
    and a.disabled_at is null
    and t.flow <> 'transfer'
    and t.kind <> 'one_time'
    and #{Sense.Accounts.not_retirement_or_health_account_sql()}
  """

  @reportable_transactions """
  select * from (#{@pending_and_reportable_transactions}) pending_and_reportable
  where not pending
  """

  # Uncategorized money in is income too. Amounts are positive.
  @income_transactions """
  select r.transaction_id, r.date, -r.amount as amount, r.category_name,
         r.category_id is distinct from r.top_level_category_id as has_subcategory
  from (#{@reportable_transactions}) r
  left join categories c on c.id = r.top_level_category_id
  where c.name = 'Income' or (c.id is null and r.amount < 0)
  """

  @doc """
  Spending minus refunds, but at least zero, keyed by `{first_day_of_month, category_id}`.
  Uncategorized money in is income, not a refund.
  """
  def net_spending_by_month_and_category(user_id, from, to) do
    """
    with reportable_transactions as (#{@reportable_transactions})
    select date_trunc('month', date::timestamp)::date as month,
           top_level_category_id as category_id,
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
          and ($4::uuid is null or $4 in (category_id, top_level_category_id))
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
  Takes a refund off the days before it as well, so that the total never goes down. The
  last day's total stays the same.
  """
  def without_decreases(daily_totals) do
    {days, _} =
      daily_totals
      |> Enum.reverse()
      |> Enum.map_reduce(nil, fn day, next_total ->
        total = if next_total, do: Decimal.min(day.total, next_total), else: day.total
        {%{day | total: total}, total}
      end)

    Enum.reverse(days)
  end

  @doc """
  Spending minus refunds of a category and its subcategories, keyed by the first day of
  each month. Negative when more came back than was spent.
  """
  def net_spending_by_month(user_id, category_id, from, to) do
    """
    with reportable_transactions as (#{@reportable_transactions})
    select date_trunc('month', date::timestamp)::date as month, sum(amount) as total
    from reportable_transactions
    where $4 in (category_id, top_level_category_id)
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
  category and nobody confirmed it, however old they are.
  """
  def list_transactions_to_review(user_id) do
    Repo.rows!(
      """
      with reportable_transactions as (#{@reportable_transactions})
      select t.id, t.date, t.name, t.short_name, t.amount, a.name as account_name, r.category_id
      from reportable_transactions r
      join transactions t on t.id = r.transaction_id
      join accounts a on a.id = t.account_id
      where r.category_id is null
         or (t.category_set_by = 'bayes' and 'category_id' <> all(t.edited_fields)
             and t.repaid_purchase_id is null)
      order by t.date desc, t.created_at desc, t.id desc
      """,
      [~D[1900-01-01], Sense.Today.date(user_id), user_id]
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
      select category_id, top_level_category_id, sum(amount) as total
      from reportable_transactions
      group by category_id, top_level_category_id, category_id is null and amount < 0
      """,
      [from, to, user_id]
    )
  end

  @doc """
  What went in or out of each top-level category. Uncategorized money in is
  `:uncategorized_income`, because it isn't a refund.
  """
  def totals_by_top_level_category(user_id, from, to) do
    user_id
    |> totals_by_category(from, to)
    |> Enum.group_by(fn row ->
      if row.top_level_category_id == nil and Decimal.negative?(row.total),
        do: :uncategorized_income,
        else: row.top_level_category_id
    end)
    |> Map.new(fn {category_id, rows} ->
      {category_id,
       Enum.reduce(rows, Decimal.new(0), fn row, sum -> Decimal.add(row.total, sum) end)}
    end)
  end

  @doc """
  The largest charge of each top-level category, largest first. Without that, rent would
  be the only one listed for a whole year.
  """
  def list_largest_transaction_by_category(user_id, from, to, limit) do
    Repo.rows!(
      """
      with largest as (
        select distinct on (r.top_level_category_id) r.transaction_id, r.top_level_category_id
        from (#{@reportable_transactions}) r
        where r.amount > 0
        order by r.top_level_category_id, r.amount desc, r.date desc, r.transaction_id
      )
      select t.id, t.date, t.name, t.short_name, t.amount, a.name as account_name,
             c.name as category_name, c.color as category_color
      from largest
      join transactions t on t.id = largest.transaction_id
      join accounts a on a.id = t.account_id
      left join categories c on c.id = largest.top_level_category_id
      order by t.amount desc, t.id
      limit $4
      """,
      [from, to, user_id, limit]
    )
  end

  @doc """
  Spending minus refunds of the merchants with the most of it. A transaction without a
  merchant counts under its name. With a category, only counts that one and its
  subcategories.
  """
  def list_top_merchants(user_id, from, to, limit, category_id \\ nil) do
    Repo.rows!(
      """
      select coalesce(t.merchant_name, regexp_replace(t.name, ' \\(\\d+ of 12\\)$', '')) as name,
             sum(r.amount) as total,
             count(*) filter (where r.amount > 0) as transaction_count
      from (#{@reportable_transactions}) r
      join transactions t on t.id = r.purchase_id
      where (r.top_level_category_id is not null or r.amount > 0)
        and ($5::uuid is null or $5 in (r.category_id, r.top_level_category_id))
      group by 1
      having sum(r.amount) > 0
      order by total desc, name
      limit $4
      """,
      [from, to, user_id, limit, category_id]
    )
  end

  @doc "Total income from the first date up to and including each day."
  def cumulative_daily_income(user_id, from, to) do
    Repo.rows!(
      """
      with daily_totals as (
        select date, sum(amount) as total from (#{@income_transactions}) income group by date
      )
      select day::date as date, coalesce(sum(daily.total) over (order by day), 0) as total
      from generate_series($1::date::timestamp, $2::date::timestamp, interval '1 day') as day
      left join daily_totals daily on daily.date = day
      order by day
      """,
      [from, to, user_id]
    )
  end

  @doc "Keyed by the first day of each month."
  def income_by_month(user_id, from, to) do
    """
    select date_trunc('month', date::timestamp)::date as month, sum(amount) as total
    from (#{@income_transactions}) income
    group by 1
    """
    |> Repo.rows!([from, to, user_id])
    |> Map.new(&{&1.month, &1.total})
  end

  @doc """
  Income keyed by where it's from: its subcategory, dividends and interest, or else the
  name of the transaction without its numbers.
  """
  def income_by_source(user_id, from, to) do
    """
    select case
             when income.has_subcategory then income.category_name
             when #{Sense.Investments.dividend_or_interest_sql()} then 'Dividends and interest'
             else initcap(trim(regexp_replace(
               regexp_replace(t.name, 'direct deposit|\\(cash\\)|[0-9#*]+', '', 'gi'), '\\s+', ' ', 'g'
             )))
           end as source,
           sum(income.amount) as total
    from (#{@income_transactions}) income
    join transactions t on t.id = income.transaction_id
    group by 1
    """
    |> Repo.rows!([from, to, user_id])
    |> Map.new(&{&1.source, &1.total})
  end

  @income_and_spending_for_plan """
  select date_trunc('month', r.date::timestamp)::date as month, r.amount, r.category_name,
         case when c.id is null then r.amount < 0 else c.name = 'Income' end as is_income
  from (#{@reportable_transactions}) r
  left join categories c on c.id = r.top_level_category_id
  """

  @doc """
  Each month's income and spending as the retirement plan counts them: with family
  gifts, even one-time ones, and with money back in a spending category lowering spending.
  """
  def monthly_income_and_spending_for_plan(user_id, from, to) do
    Repo.rows!(
      """
      select month::date as month,
             coalesce(-sum(amount) filter (where is_income), 0) as income,
             coalesce(sum(amount) filter (where not is_income), 0) as spending
      from generate_series($1::date::timestamp, $2::date::timestamp, interval '1 month') as month
      left join (
        #{@income_and_spending_for_plan}
        union all
        select date_trunc('month', t.date::timestamp)::date, t.amount, c.name, true
        from transactions t
        join accounts a on a.id = t.account_id
        join categories c on c.id = t.category_id
        where t.user_id = $3
          and t.date between $1 and $2
          and t.kind = 'one_time'
          and c.name = 'Family gifts'
          and not t.excluded
          and not t.pending
          and a.disabled_at is null
          and t.flow <> 'transfer'
      ) classified using (month)
      group by month
      order by month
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
        with classified as (#{@income_and_spending_for_plan}),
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
