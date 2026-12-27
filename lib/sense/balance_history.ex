defmodule Sense.BalanceHistory do
  alias Sense.Repo

  @maximum_points 370

  @doc """
  Net worth between two dates. Closed accounts count until the day before they
  were closed.
  """
  def net_worth(user_id, from, to) do
    Repo.rows!(
      """
      select day::date as date,
             coalesce(sum((
               select case when a.classification = 'asset' then b.balance else -b.balance end
               from balances b
               where b.account_id = a.id and b.date <= day
               order by b.date desc
               limit 1
             )), 0) as value
      from generate_series($2::date::timestamp, $1::date::timestamp, make_interval(days => -$3::int)) as day
      left join accounts a
        on a.user_id = $4
       and (a.disabled_at is null or day < a.disabled_at::date)
      group by day
      order by day
      """,
      [from, to, days_between_points(from, to), user_id]
    )
  end

  @doc "One account's balance. A credit card's balance is the amount owed."
  def account_balance(account_id, from, to) do
    Repo.rows!(
      """
      select day::date as date,
             coalesce((
               select b.balance
               from balances b
               where b.account_id = a.id and b.date <= day
               order by b.date desc
               limit 1
             ), 0) as value
      from accounts a
      cross join generate_series($2::date::timestamp, $1::date::timestamp, make_interval(days => -$3::int)) as day
      where a.id = $4
      order by day
      """,
      [from, to, days_between_points(from, to), account_id]
    )
  end

  @doc "The first day with a balance, or nil when there are none."
  def first_date(user_id) do
    [%{date: date}] =
      Repo.rows!(
        """
        select min(b.date) as date
        from balances b
        join accounts a on a.id = b.account_id
        where a.user_id = $1
        """,
        [user_id]
      )

    date
  end

  @doc "How far apart to place points, so that a chart doesn't get too many."
  def days_between_points(from, to), do: div(Date.diff(to, from), @maximum_points) + 1
end
