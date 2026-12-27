defmodule Sense.Splits do
  @moduledoc """
  Divides a transaction into parts with their own names and categories. The
  original stays in the database, excluded, so that balances and bank syncs can
  still use it.
  """

  alias Sense.{Categories, Repo, TransactionEditing}

  def list_parts(transaction_id) do
    Repo.rows!(
      """
      select t.id, t.name, t.amount, t.date, t.excluded, t.category_id,
             c.name as category_name, c.color as category_color
      from transactions t
      left join categories c on c.id = t.category_id
      where t.split_from_id = $1
      order by t.date, t.created_at, t.id
      """,
      [transaction_id]
    )
  end

  def splittable?(transaction) do
    not (transaction.pending or transaction.split_from_id != nil or
           TransactionEditing.transfer?(transaction) or
           (transaction.excluded and not transaction.split))
  end

  @doc """
  Replaces the transaction's parts. Each part has a name, an amount, a category,
  whether it's excluded, and a date. The amounts must add up to the original.
  """
  def split(user_id, transaction_id, parts) do
    Repo.transact(fn ->
      TransactionEditing.lock_transactions([transaction_id])
      transaction = TransactionEditing.get(user_id, transaction_id)

      with :ok <- check_splittable(transaction),
           :ok <- check_parts(user_id, parts, transaction.amount),
           :ok <- delete_parts(transaction_id) do
        Enum.each(parts, &insert_part(transaction_id, &1))

        Repo.query!(
          "update transactions set excluded = true, repaid_purchase_id = null, updated_at = now() where id = $1",
          [transaction_id]
        )

        {:ok, nil}
      end
    end)
  end

  @doc "Divides a yearly charge into one part for each month of its year."
  def spread_over_year(user_id, transaction_id) do
    transaction = TransactionEditing.get(user_id, transaction_id)
    split(user_id, transaction_id, monthly_parts(transaction))
  end

  def monthly_parts(transaction) do
    monthly_amount = transaction.amount |> Decimal.div(12) |> Decimal.round(2)
    last_amount = Decimal.sub(transaction.amount, Decimal.mult(monthly_amount, 11))

    for month <- 1..12 do
      %{
        name: "#{transaction.name} (#{month} of 12)",
        amount: if(month == 12, do: last_amount, else: monthly_amount),
        category_id: transaction.category_id,
        excluded: false,
        date: Date.new!(transaction.date.year, month, 1)
      }
    end
  end

  def undo_split(transaction_id) do
    Repo.transact(fn ->
      TransactionEditing.lock_transactions([transaction_id])

      with :ok <- delete_parts(transaction_id) do
        Repo.query!(
          """
          update transactions
          set excluded = false, updated_at = now(),
              edited_fields = array(
                select unnest(edited_fields) union select 'excluded'::transaction_field order by 1
              )
          where id = $1
          """,
          [transaction_id]
        )

        {:ok, nil}
      end
    end)
  end

  defp check_splittable(transaction) do
    if splittable?(transaction), do: :ok, else: {:error, "This transaction can't be split."}
  end

  defp check_parts(user_id, parts, total) do
    sum = Enum.reduce(parts, Decimal.new(0), &Decimal.add(&1.amount, &2))

    cond do
      length(parts) < 2 ->
        {:error, "Add at least two parts."}

      Enum.any?(parts, &(String.trim(&1.name) == "")) ->
        {:error, "Give every part a name."}

      not Decimal.equal?(sum, total) ->
        {:error, "The parts must add up to the original amount."}

      not Categories.all_allowed?(user_id, Enum.map(parts, & &1.category_id)) ->
        {:error, "Choose a category from the list."}

      true ->
        :ok
    end
  end

  defp delete_parts(transaction_id) do
    [%{in_transfer: in_transfer}] =
      Repo.rows!(
        """
        select exists (
          select 1
          from transactions part
          join transfers on part.id in (transfers.inflow_transaction_id, transfers.outflow_transaction_id)
          where part.split_from_id = $1
        ) as in_transfer
        """,
        [transaction_id]
      )

    if in_transfer do
      {:error, "A part of this split is linked as a transfer. Unlink it first."}
    else
      transaction_id
      |> list_parts()
      |> Enum.map(& &1.id)
      |> TransactionEditing.delete_with_split_parts()

      :ok
    end
  end

  defp insert_part(transaction_id, part) do
    Repo.query!(
      """
      insert into transactions (
        split_from_id, account_id, user_id, name, amount, date, category_id, excluded, merchant_name,
        kind, investment_activity_label, import_id, created_at, updated_at
      )
      select id, account_id, user_id, $2, $3, $4, $5, $6, merchant_name, kind,
             investment_activity_label, import_id, clock_timestamp(), clock_timestamp()
      from transactions
      where id = $1
      """,
      [
        transaction_id,
        String.trim(part.name),
        part.amount,
        part.date,
        part.category_id,
        part.excluded
      ]
    )
  end
end
