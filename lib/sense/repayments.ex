defmodule Sense.Repayments do
  @moduledoc """
  Links money that came back to the purchase it pays back. Reports count a linked
  repayment on the date and in the category of its purchase.
  """

  alias Sense.{Repo, TransactionEditing}

  @days_until_repaid 365

  def repayment?(transaction) do
    Decimal.negative?(transaction.amount) and
      not (transaction.excluded or transaction.split or TransactionEditing.transfer?(transaction))
  end

  @doc "The purchase this transaction pays back, or nil."
  def purchase(transaction_id) do
    """
    select purchase.id, purchase.short_name, purchase.date, purchase.amount
    from transactions t
    join transactions purchase on purchase.id = t.repaid_purchase_id
    where t.id = $1
    """
    |> Repo.rows!([transaction_id])
    |> List.first()
  end

  @doc "What was paid back of this purchase, oldest first."
  def list_repayments(purchase_id) do
    Repo.rows!(
      """
      select id, short_name, date, amount
      from transactions
      where repaid_purchase_id = $1 and not excluded
      order by date, created_at
      """,
      [purchase_id]
    )
  end

  @doc """
  Purchases of the year before the repayment whose name, note or amount matches the
  search. Purchases of the same amount come first, then the latest.
  """
  def possible_purchases(user_id, transaction_id, search, limit) do
    Repo.rows!(
      """
      select purchase.id, purchase.short_name, purchase.date, purchase.amount
      from transactions t
      join transactions purchase
        on purchase.user_id = t.user_id
       and purchase.date between t.date - #{@days_until_repaid} and t.date
       and purchase.flow = 'expense'
       and not purchase.excluded
      join accounts a on a.id = purchase.account_id and a.disabled_at is null
      where t.id = $2
        and t.user_id = $1
        and ($3 = ''
             or position(lower($3) in lower(purchase.name)) > 0
             or position(lower($3) in lower(purchase.notes)) > 0
             or $4::numeric in (purchase.amount, trunc(purchase.amount)))
      order by purchase.amount = -t.amount desc, purchase.date desc, purchase.id
      limit $5
      """,
      [
        user_id,
        transaction_id,
        String.trim(search),
        Sense.Transactions.Filters.amount(search),
        limit
      ]
    )
  end

  def link(user_id, transaction_id, purchase_id) do
    transaction = TransactionEditing.get(user_id, transaction_id)
    purchase = TransactionEditing.get(user_id, purchase_id)

    cond do
      not repayment?(transaction) or purchase == nil or not Decimal.positive?(purchase.amount) ->
        {:error, "These two transactions can't be linked."}

      purchase.category_id == nil ->
        {:error, "Give the purchase a category first."}

      true ->
        set_purchase(transaction.id, purchase.id)
    end
  end

  def unlink(transaction_id), do: set_purchase(transaction_id, nil)

  defp set_purchase(transaction_id, purchase_id) do
    Repo.query!(
      "update transactions set repaid_purchase_id = $2, updated_at = now() where id = $1",
      [transaction_id, purchase_id]
    )

    {:ok, nil}
  end
end
