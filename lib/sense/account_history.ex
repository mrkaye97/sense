defmodule Sense.AccountHistory do
  @moduledoc """
  An account's positions and balances on every day, calculated from its
  transactions, trades, valuations, bank holdings and prices.

  `accounts.history_valid_until` is the last day that is up to date. It's null when
  nothing has been calculated yet. Database triggers lower it when something that the
  history depends on changes.
  """

  alias Sense.{BalanceCalculation, HoldingCalculation, Repo}

  def bring_all_up_to_date(user_id, today) do
    for %{id: id} <-
          Repo.rows!(
            """
            select id from accounts
            where user_id = $1
              and (history_valid_until is null or history_valid_until < $2)
            """,
            [user_id, today]
          ) do
      bring_up_to_date(id, today)
    end

    :ok
  end

  def bring_up_to_date(account_id, today) do
    {:ok, _} =
      Repo.transact(fn ->
        [%{valid_until: valid_until}] =
          Repo.rows!(
            "select history_valid_until as valid_until from accounts where id = $1 for update",
            [account_id]
          )

        if valid_until == nil or Date.before?(valid_until, today) do
          account = load_account(account_id, today)
          known_day = valid_until && load_known_day(account, valid_until)
          store(account_id, calculate_from(account, known_day, today), today)
        end

        {:ok, nil}
      end)

    :ok
  end

  # Quantities and the cash of linked accounts are calculated backwards from today,
  # so a change can also affect the days before it. Then the known day no longer
  # comes out as it was stored, and everything is calculated again.
  defp calculate_from(account, nil, today), do: calculate(account, nil, today)

  defp calculate_from(account, known_day, today) do
    history = calculate(account, known_day, today)

    if on_day(history, known_day.date) == on_day(known_day, known_day.date),
      do: history,
      else: calculate(account, nil, today)
  end

  defp on_day(%{holdings: holdings, balances: balances}, date) do
    %{
      positions:
        for(
          h <- holdings,
          h.date == date and not Decimal.equal?(h.quantity, 0),
          into: %{},
          do: {h.security_id, {rounded(h.quantity), h.average_cost && rounded(h.average_cost)}}
        ),
      balances: for(b <- balances, b.date == date, do: {rounded(b.balance), rounded(b.cash)})
    }
  end

  defp rounded(decimal), do: decimal |> Decimal.round(4) |> Decimal.normalize()

  # The bank's reports replace what was calculated, so a day with a report doesn't
  # show whether the calculation still gives the same quantities.
  defp load_known_day(account, valid_until) do
    known_day =
      Repo.rows!(
        """
        select date, balance, cash_balance as cash
        from balances b
        where account_id = $1 and date <= $2 and date > $3 and date >= $4
          and not exists (
            select 1 from bank_holdings h
            where h.account_id = b.account_id and h.date = b.date
          )
        order by date desc
        limit 1
        """,
        [account.id, valid_until, account.first_entry_date, account.first_balance_date]
      )

    with [balance] <- known_day do
      holdings =
        Repo.rows!(
          """
          select security_id, $2::date as date, quantity, average_cost,
                 lower(held_during) as held_since
          from positions
          where account_id = $1 and held_during @> $2::date
          """,
          [account.id, balance.date]
        )

      %{date: balance.date, balances: [balance], holdings: holdings}
    else
      [] -> nil
    end
  end

  defp calculate(account, known_day, today) do
    history_start = Date.add(account.first_entry_date, -1)
    first_date = if known_day, do: known_day.date, else: history_start

    holdings =
      HoldingCalculation.daily_holdings(
        first_date,
        today,
        load_trades(account.id),
        load_bank_holdings(account.id),
        load_market_prices(account.id, history_start, first_date),
        load_stock_splits()
      )

    %{
      known_day: known_day,
      holdings: holdings,
      balances: daily_balances(account, known_day, holdings, today)
    }
  end

  defp store(account_id, history, today) do
    first_date = history.known_day && history.known_day.date
    store_positions(account_id, positions(history, today), first_date)
    store_balances(account_id, history.balances, first_date)
    store_current_balance_of_manual_account(account_id, List.last(history.balances))

    Repo.query!("update accounts set history_valid_until = $2 where id = $1", [
      account_id,
      today
    ])
  end

  defp daily_balances(account, known_day, holdings, today) do
    first_date = if known_day, do: known_day.date, else: account.first_balance_date
    cash_changes = load_cash_changes(account, first_date, today)
    valuations = load_valuations(account.id, today)
    opening = Enum.find(valuations, &(&1.kind == "opening_anchor"))
    holdings_values = Enum.reduce(holdings, %{}, &add_to_holdings_value/2)

    if account.linked do
      current =
        Enum.find(valuations, &(&1.kind == "current_anchor")) ||
          %{date: today, balance: account.balance}

      reconciliations =
        for v <- valuations, v.kind == "reconciliation", into: %{}, do: {v.date, v.balance}

      BalanceCalculation.backward_from_current_balance(
        first_date,
        current,
        opening,
        cash_changes,
        holdings_values,
        reconciliations
      )
    else
      {starting_balance, cash_changes} =
        case known_day do
          %{balances: [%{balance: balance}]} -> {balance, Map.delete(cash_changes, first_date)}
          nil -> {if(opening, do: opening.balance, else: Decimal.new(0)), cash_changes}
        end

      BalanceCalculation.forward_from_opening_balance(
        first_date,
        account.last_entry_date || today,
        starting_balance,
        cash_changes,
        holdings_values,
        Map.new(valuations, &{&1.date, &1.balance})
      )
    end
  end

  defp add_to_holdings_value(holding, values) do
    Map.update(values, holding.date, holding.amount, &Decimal.add(&1, holding.amount))
  end

  # A position held on the known day began earlier, and one held today has no end.
  defp positions(history, today) do
    held_since =
      if history.known_day,
        do: Map.new(history.known_day.holdings, &{{&1.security_id, &1.date}, &1.held_since}),
        else: %{}

    for position <- HoldingCalculation.positions(history.holdings) do
      %{
        position
        | first_day:
            Map.get(held_since, {position.security_id, position.first_day}, position.first_day),
          last_day: if(position.last_day != today, do: position.last_day)
      }
    end
  end

  # Ranges can't overlap, so the old ones are deleted in a statement of their own.
  defp store_positions(account_id, positions, first_date) do
    calculated = """
    select security_id, daterange(first_day, last_day, '[]') as held_during, quantity, average_cost
    from unnest($2::uuid[], $3::date[], $4::date[], $5::numeric[], $6::numeric[])
      as row (security_id, first_day, last_day, quantity, average_cost)
    """

    values = [
      account_id,
      Enum.map(positions, & &1.security_id),
      Enum.map(positions, & &1.first_day),
      Enum.map(positions, & &1.last_day),
      Enum.map(positions, & &1.quantity),
      Enum.map(positions, & &1.average_cost)
    ]

    Repo.query!(
      """
      delete from positions p
      where p.account_id = $1
        and p.held_during && daterange($7, null)
        and not exists (
          select 1 from (#{calculated}) c
          where (c.security_id, c.held_during, c.quantity, c.average_cost)
            is not distinct from (p.security_id, p.held_during, p.quantity, p.average_cost)
        )
      """,
      values ++ [first_date]
    )

    Repo.query!(
      """
      insert into positions (account_id, security_id, held_during, quantity, average_cost)
      select $1, c.security_id, c.held_during, c.quantity, c.average_cost
      from (#{calculated}) c
      where not exists (
        select 1 from positions p
        where p.account_id = $1 and p.security_id = c.security_id and p.held_during = c.held_during
      )
      """,
      values
    )
  end

  defp store_balances(account_id, balances, first_date) do
    Repo.query!(
      """
      with calculated as (
        select * from unnest($2::date[], $3::numeric[], $4::numeric[]) as row (date, balance, cash)
      ),
      removed as (
        delete from balances b
        where b.account_id = $1
          and ($5::date is null or b.date >= $5)
          and not exists (select 1 from calculated c where c.date = b.date)
      )
      insert into balances (account_id, date, balance, cash_balance)
      select $1, date, balance, cash
      from calculated
      on conflict (account_id, date) do update
      set balance = excluded.balance, cash_balance = excluded.cash_balance
      where (balances.balance, balances.cash_balance)
        is distinct from (excluded.balance, excluded.cash_balance)
      """,
      [
        account_id,
        Enum.map(balances, & &1.date),
        Enum.map(balances, & &1.balance),
        Enum.map(balances, & &1.cash),
        first_date
      ]
    )
  end

  # A linked account's current balance comes from its bank.
  defp store_current_balance_of_manual_account(account_id, last_balance) do
    Repo.query!(
      """
      update accounts a
      set balance = $2, cash_balance = $3, updated_at = now()
      where a.id = $1
        and a.disabled_at is null
        and a.plaid_id is null
        and (a.balance, a.cash_balance) is distinct from ($2, $3)
      """,
      [account_id, last_balance.balance, last_balance.cash]
    )
  end

  defp load_account(account_id, today) do
    [account] =
      Repo.rows!(
        """
        with entries as (
          select date, pending, null::valuation_kind as valuation_kind
          from transactions where account_id = $1 and split_from_id is null
          union all
          select date, false, null from trades where account_id = $1
          union all
          select date, false, kind from valuations where account_id = $1
        )
        select a.id, a.balance, a.classification,
               a.plaid_id is not null as linked,
               coalesce(min(e.date), $2) as first_entry_date,
               max(e.date) filter (where e.date <= $2 and not e.pending) as last_entry_date,
               least(
                 coalesce(
                   min(e.date) filter (where e.valuation_kind = 'opening_anchor'),
                   least(
                     min(e.date) filter (where e.valuation_kind is not null),
                     min(e.date) filter (where e.valuation_kind is null) - 1
                   )
                 ),
                 min(e.date) filter (where not e.pending),
                 $2
               ) as first_balance_date
        from accounts a
        left join entries e on true
        where a.id = $1
        group by a.id
        """,
        [account_id, today]
      )

    account
  end

  defp load_trades(account_id) do
    Repo.rows!(
      """
      select security_id, date, qty as quantity, price, investment_activity_label as label
      from trades
      where account_id = $1
      order by date, created_at, qty < 0, id
      """,
      [account_id]
    )
  end

  defp load_bank_holdings(account_id) do
    Repo.rows!(
      """
      select security_id, date, quantity, price, amount, average_cost
      from bank_holdings
      where account_id = $1
      order by date
      """,
      [account_id]
    )
  end

  # Includes the last price before `first_date`, for days without a price.
  defp load_market_prices(account_id, history_start, first_date) do
    """
    with held as (
      select security_id from trades
      where account_id = $1
      union
      select security_id from bank_holdings
      where account_id = $1
    ),
    needed as materialized (
      select security_id,
             coalesce(
               (select max(date) from security_prices p
                where p.security_id = held.security_id and p.date between $2 and $3),
               $3
             ) as first_date
      from held
    )
    select p.security_id, p.date, p.price
    from needed
    join security_prices p on p.security_id = needed.security_id and p.date >= needed.first_date
    """
    |> Repo.rows!([account_id, history_start, first_date])
    |> Map.new(&{{&1.security_id, &1.date}, &1.price})
  end

  defp load_stock_splits do
    """
    select security_id, ex_date as date, numerator, denominator
    from security_splits
    order by ex_date
    """
    |> Repo.rows!()
    |> Enum.group_by(& &1.security_id)
  end

  # A charge spread over several months still left the account on one day, so the
  # original charge counts and its monthly parts don't. For other splits it's the
  # other way around.
  #
  # Banks don't report a certificate of deposit anymore once it matured, so nothing shows
  # that the account held it before. Leaving out its payout counts it as cash until then.
  defp load_cash_changes(account, first_date, today) do
    """
    with moved as (
      select t.date, t.amount
      from transactions t
      where t.account_id = $1
        and not t.pending
        and t.name not ilike '%redemption payout%'
        and (not exists (select 1 from transactions part where part.split_from_id = t.id)
             or #{spread_over_dates_sql("t")})
        and not exists (
          select 1 from transactions original
          where original.id = t.split_from_id and #{spread_over_dates_sql("original")}
        )
      union all
      select date, amount from trades where account_id = $1
    )
    select date, sum(amount) * case when $3::text = 'asset' then -1 else 1 end as change
    from moved
    where date between $4 and $2
    group by date
    """
    |> Repo.rows!([account.id, today, account.classification, first_date])
    |> Map.new(&{&1.date, &1.change})
  end

  defp load_valuations(account_id, today) do
    Repo.rows!(
      """
      select date, balance, kind
      from valuations
      where account_id = $1 and date <= $2
      """,
      [account_id, today]
    )
  end

  defp spread_over_dates_sql(transaction) do
    "exists (select 1 from transactions part where part.split_from_id = #{transaction}.id and part.date <> #{transaction}.date)"
  end
end
