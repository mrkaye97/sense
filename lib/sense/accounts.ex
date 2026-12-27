defmodule Sense.Accounts do
  alias Sense.Repo

  @account_columns """
  a.id, a.name, a.type, a.subtype, a.classification, a.institution_name,
  a.balance, a.cash_balance, a.paycheck_contribution, a.plaid_item_id as bank_id,
  case when a.disabled_at is null then 'active' else 'disabled' end as status,
  a.created_at, a.updated_at
  """

  @doc "A SQL condition on the accounts alias `a`."
  def not_retirement_or_health_account_sql do
    """
    coalesce(a.subtype, '') not in (
      '401k', 'roth_401k', '403b', '457b', 'tsp', 'ira', 'roth_ira', 'sep_ira', 'simple_ira',
      '529_plan', 'hsa', 'pension', 'retirement'
    )
    """
  end

  def list_open_accounts(user_id) do
    Repo.rows!(
      """
      select #{@account_columns}
      from accounts a
      where a.user_id = $1 and a.disabled_at is null
      order by a.type, lower(a.name)
      """,
      [user_id]
    )
  end

  def get_account(user_id, id) do
    "select #{@account_columns} from accounts a where a.user_id = $1 and a.id::text = $2"
    |> Repo.rows!([user_id, id])
    |> List.first()
  end

  def net_worth(accounts) do
    Enum.reduce(accounts, Decimal.new(0), &Decimal.add(signed_balance(&1), &2))
  end

  @doc "The money in checking accounts minus what is owed on credit cards."
  def net_cash(accounts) do
    accounts
    |> Enum.filter(&(&1.subtype == "checking" or &1.type == "CreditCard"))
    |> net_worth()
  end

  @doc "What the account adds to the net worth. Negative when money is owed."
  def signed_balance(%{classification: "liability", balance: balance}),
    do: Decimal.negate(balance)

  def signed_balance(%{balance: balance}), do: balance

  @doc "What the bank last reported. A missing average cost comes from the trades."
  def current_holdings(account_ids) do
    Repo.rows!(
      """
      select h.account_id, h.security_id, s.ticker, s.name, s.maturity_date, h.quantity, h.price, h.amount, h.date,
             coalesce(h.average_cost, p.average_cost) as average_cost
      from bank_holdings h
      join securities s on s.id = h.security_id
      left join positions p
        on p.account_id = h.account_id
       and p.security_id = h.security_id
       and p.held_during @> h.date
      where h.account_id = any($1)
        and h.date = (select max(date) from bank_holdings where account_id = h.account_id)
        and h.quantity <> 0
      order by h.amount desc
      """,
      [account_ids]
    )
  end

  @doc "Certificates of deposit and bonds, the next one to mature first."
  def list_maturing_holdings(account_ids) do
    account_ids
    |> current_holdings()
    |> Enum.filter(& &1.maturity_date)
    |> Enum.sort_by(& &1.maturity_date, Date)
  end

  @doc "Newest first. A nil account or date doesn't filter."
  def list_trades(user_id, account_id, from) do
    Repo.rows!(
      """
      select t.id, t.date, t.name, t.amount, t.qty, t.price, t.investment_activity_label,
             a.id as account_id, a.name as account_name, a.type as account_type,
             s.id as security_id, s.ticker, s.name as security_name
      from trades t
      join accounts a on a.id = t.account_id
      left join securities s on s.id = t.security_id
      where a.user_id = $1
        and a.disabled_at is null
        and ($2::text is null or a.id::text = $2)
        and ($3::date is null or t.date >= $3)
      order by t.date desc, t.created_at desc, t.id desc
      """,
      [user_id, account_id, from]
    )
  end

  @doc """
  Transactions, trades and valuations, newest first. Leaves out the balances a bank
  reported on earlier days, and money moved in or out of a brokerage's cash.
  """
  def list_entries(account_id, limit, offset) do
    Repo.rows!(
      """
      with entries as (
        select t.id, t.date, t.name, t.short_name, t.amount, t.excluded, 'Transaction' as type,
               case when purchase.id is null then t.category_id else purchase.category_id end
                 as category_id,
               t.kind, t.pending, t.repaid_purchase_id, t.created_at
        from transactions t
        left join transactions purchase on purchase.id = t.repaid_purchase_id
        where t.account_id = $1
          and not exists (select 1 from transactions part where part.split_from_id = t.id)
        union all
        select id, date, name, null, amount, false, 'Trade', null, null, false, null, created_at
        from trades
        where account_id = $1
          and name not ilike '%core account%'
        union all
        select null, v.date,
               case
                 when v.kind = 'opening_anchor' and a.type = 'Investment' then 'Opening account value'
                 when v.kind = 'opening_anchor' then 'Opening balance'
                 when v.kind = 'current_anchor' and a.type = 'Investment' then 'Current account value'
                 when v.kind = 'current_anchor' then 'Current balance'
                 when a.type = 'Investment' then 'Manual value update'
                 else 'Manual balance update'
               end,
               null, v.balance, false, 'Valuation', null, null, false, null, v.created_at
        from valuations v
        join accounts a on a.id = v.account_id
        where a.id = $1
          and not (v.kind = 'reconciliation' and a.plaid_id is not null)
      )
      select e.id, e.date, e.name, e.short_name, e.amount, e.excluded, e.type,
             c.name as category_name, c.color as category_color, e.kind, e.pending, e.repaid_purchase_id
      from entries e
      left join categories c on c.id = e.category_id
      order by e.date desc, (e.type = 'Valuation') desc, e.created_at desc, e.id desc
      limit $2 offset $3
      """,
      [account_id, limit, offset]
    )
  end
end
