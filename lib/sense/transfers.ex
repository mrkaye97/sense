defmodule Sense.Transfers do
  @moduledoc "Links the two sides of money moved between the user's own accounts."

  alias Sense.{Repo, TransactionEditing}

  @days_between_sides 4

  @doc "The other side of the transfer this transaction belongs to, or nil."
  def other_side(transaction_id) do
    """
    select tr.id as transfer_id, t.id as transaction_id, t.name, t.date, a.name as account_name
    from transfers tr
    join transactions t
      on t.id = case when tr.inflow_transaction_id = $1
                               then tr.outflow_transaction_id else tr.inflow_transaction_id end
    join accounts a on a.id = t.account_id
    where $1 in (tr.inflow_transaction_id, tr.outflow_transaction_id)
    """
    |> Repo.rows!([transaction_id])
    |> List.first()
  end

  @doc "Transactions of the opposite amount in other accounts, closest date first."
  def possible_other_sides(transaction_id) do
    Repo.rows!(
      """
      select other.id as transaction_id, other.name, other.date, a.name as account_name
      from transactions t
      join transactions other
        on other.amount = -t.amount
       and other.account_id <> t.account_id
       and other.date between t.date - $2::int and t.date + $2::int
       and not other.excluded
      join accounts own on own.id = t.account_id
      join accounts a on a.id = other.account_id and a.user_id = own.user_id and a.disabled_at is null
      where t.id = $1
        and t.amount <> 0
        and not t.excluded
        and not exists (
          select 1 from transfers tr
          where tr.inflow_transaction_id in (t.id, other.id)
             or tr.outflow_transaction_id in (t.id, other.id)
        )
      order by abs(other.date - t.date), other.id
      """,
      [transaction_id, @days_between_sides]
    )
  end

  @doc """
  Links transactions of opposite amounts that nobody has rejected as a match,
  closest dates first. Money leaving a credit card is left out: it's almost always
  a purchase that happens to have the same amount as something else.
  """
  def link_matching do
    Repo.transact(fn ->
      """
      select outflow.id as outflow_id, inflow.id as inflow_id
      from transactions inflow
      join transactions outflow
        on outflow.amount = -inflow.amount
       and outflow.account_id <> inflow.account_id
       and outflow.date between inflow.date - $1::int and inflow.date + $1::int
       and not outflow.excluded
      join accounts to_account on to_account.id = inflow.account_id and to_account.disabled_at is null
      join accounts from_account
        on from_account.id = outflow.account_id
       and from_account.user_id = to_account.user_id
       and from_account.disabled_at is null
      where inflow.amount < 0
        and not inflow.excluded
        and from_account.type <> 'CreditCard'
        and not exists (select 1 from transactions part where part.split_from_id in (inflow.id, outflow.id))
        and not exists (
          select 1 from transfers tr
          where tr.inflow_transaction_id in (inflow.id, outflow.id)
             or tr.outflow_transaction_id in (inflow.id, outflow.id)
        )
        and not exists (
          select 1 from rejected_transfers rejected
          where rejected.inflow_transaction_id = inflow.id
            and rejected.outflow_transaction_id = outflow.id
        )
      order by abs(outflow.date - inflow.date), inflow.date, inflow.id, outflow.id
      """
      |> Repo.rows!([@days_between_sides])
      |> Enum.reduce(MapSet.new(), fn %{outflow_id: outflow_id, inflow_id: inflow_id}, linked ->
        if outflow_id in linked or inflow_id in linked do
          linked
        else
          insert(outflow_id, inflow_id)
          MapSet.union(linked, MapSet.new([outflow_id, inflow_id]))
        end
      end)

      {:ok, nil}
    end)
  end

  def link(transaction_id, other_transaction_id) do
    Repo.transact(fn ->
      TransactionEditing.lock_transactions([transaction_id, other_transaction_id])

      if Enum.any?(
           possible_other_sides(transaction_id),
           &(&1.transaction_id == other_transaction_id)
         ) do
        insert(transaction_id, other_transaction_id)
        {:ok, nil}
      else
        {:error, "These two transactions can't be linked anymore."}
      end
    end)
  end

  @doc """
  Records that the two sides aren't a match. A trigger makes both of them ordinary
  transactions. It also does that when a bank changes the amount of one side.
  """
  def unlink(transfer_id) do
    Repo.transact(fn ->
      Repo.query!(
        """
        with removed as (
          delete from transfers where id = $1
          returning inflow_transaction_id, outflow_transaction_id
        )
        insert into rejected_transfers (inflow_transaction_id, outflow_transaction_id)
        select inflow_transaction_id, outflow_transaction_id from removed
        on conflict do nothing
        """,
        [transfer_id]
      )

      {:ok, nil}
    end)
  end

  defp insert(transaction_id, other_transaction_id) do
    Repo.query!(
      """
      with sides as (
        select outflow.id as outflow_id, inflow.id as inflow_id, outflow.user_id,
               case
                 when to_account.type = 'CreditCard' then 'cc_payment'::transaction_kind
                 when to_account.type = 'Investment' and from_account.type <> 'Investment'
                   then 'investment_contribution'
                 else 'funds_movement'
               end as outflow_kind
        from transactions outflow
        join transactions inflow on inflow.id = any($1) and inflow.amount < 0
        join accounts from_account on from_account.id = outflow.account_id
        join accounts to_account on to_account.id = inflow.account_id
        where outflow.id = any($1) and outflow.amount > 0
      ),
      transfer as (
        insert into transfers (inflow_transaction_id, outflow_transaction_id)
        select inflow_id, outflow_id from sides
      )
      update transactions t
      set kind = case when t.id = sides.inflow_id then 'funds_movement' else sides.outflow_kind end,
          category_id = case
            when t.id = sides.outflow_id and sides.outflow_kind = 'investment_contribution'
              then coalesce(t.category_id, (
                select c.id from categories c
                where c.user_id = sides.user_id and c.name = 'Investment Contributions'
              ))
            else t.category_id
          end,
          updated_at = now()
      from sides
      where t.id in (sides.inflow_id, sides.outflow_id)
      """,
      [[transaction_id, other_transaction_id]]
    )
  end
end
