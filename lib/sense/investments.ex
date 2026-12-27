defmodule Sense.Investments do
  @moduledoc "What open investment accounts are worth, and how much of it is growth."

  alias Sense.{BalanceHistory, Repo}

  @doc "A SQL condition on the transactions alias `t`. Banks label most of these as \"Other\"."
  def dividend_or_interest_sql, do: "t.name ~* '\\m(dividend|interest)\\M'"

  @doc """
  Each account's value on evenly spaced days, with the money added since the first of
  those days. Taking money out makes `added` smaller. What an account held on its first
  day counts as added on that day.
  """
  def daily_values(user_id, from, to) do
    """
    with first_balances as (
      select distinct on (b.account_id) b.account_id, b.date, b.balance
      from balances b
      join accounts a on a.id = b.account_id
      where a.user_id = $4 and a.type = 'Investment'
      order by b.account_id, b.date
    ),
    moved as (
      select account_id, date, balance as added from first_balances
      union all
      select t.account_id, t.date, -t.amount
      from transactions t
      join first_balances first on first.account_id = t.account_id
      where t.date > first.date
        and t.split_from_id is null
        and not t.pending
        and not #{dividend_or_interest_sql()}
        and t.name !~* '\\m(distribution|redemption payout)\\M'
    )
    select a.id as account_id, day::date as date,
           coalesce((
             select b.balance from balances b
             where b.account_id = a.id and b.date <= day
             order by b.date desc
             limit 1
           ), 0) as value,
           coalesce((
             select sum(added) from moved
             where moved.account_id = a.id and moved.date <= day
           ), 0) as added
    from accounts a
    cross join generate_series($2::date::timestamp, $1::date::timestamp, make_interval(days => -$3::int)) as day
    where a.user_id = $4 and a.type = 'Investment' and a.disabled_at is null
    order by a.id, day
    """
    |> Repo.rows!([from, to, BalanceHistory.days_between_points(from, to), user_id])
    |> Enum.group_by(& &1.account_id)
    |> Map.new(fn {account_id, [first | _] = days} ->
      {account_id, Enum.map(days, &%{&1 | added: Decimal.sub(&1.added, first.added)})}
    end)
  end

  @doc "Adds up the accounts, day by day."
  def total_daily_values(daily_values) do
    daily_values
    |> Map.values()
    |> Enum.zip_with(fn accounts ->
      %{
        date: hd(accounts).date,
        value: sum(accounts, & &1.value),
        added: sum(accounts, & &1.added)
      }
    end)
  end

  @doc """
  Growth is what the value rose by without the money added. The rate compares it with
  the average amount that was invested, and is nil when nothing was.
  """
  def growth([first | _] = days) do
    last = List.last(days)
    growth = last.value |> Decimal.sub(first.value) |> Decimal.sub(last.added)

    invested =
      days |> sum(& &1.added) |> Decimal.div(length(days)) |> Decimal.add(first.value)

    %{
      started_with: first.value,
      added: last.added,
      growth: growth,
      rate: if(Decimal.positive?(invested), do: Decimal.div(growth, invested)),
      value: last.value
    }
  end

  @doc "Adds up the same security in different accounts, largest first."
  def combine_holdings(holdings) do
    holdings
    |> Enum.group_by(& &1.security_id)
    |> Enum.map(fn {_, [holding | _] = held} ->
      cost =
        if Enum.all?(held, & &1.average_cost),
          do: sum(held, &Decimal.mult(&1.quantity, &1.average_cost))

      value = sum(held, & &1.amount)

      %{
        ticker: holding.ticker,
        name: holding.name,
        value: value,
        cost: cost,
        gain: cost && Decimal.sub(value, cost)
      }
    end)
    |> Enum.sort_by(& &1.value, {:desc, Decimal})
  end

  defp sum(rows, amount), do: Enum.reduce(rows, Decimal.new(0), &Decimal.add(amount.(&1), &2))
end
