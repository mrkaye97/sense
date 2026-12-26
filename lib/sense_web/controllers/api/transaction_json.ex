defmodule SenseWeb.Api.TransactionJSON do
  import SenseWeb.Api.Response

  alias Sense.DerivedId

  @doc """
  `transaction` comes from `Sense.Transactions.list/4` or
  `Sense.TransactionEditing.get/2`. Amounts are positive for money out, like in
  the database. The app's `signed_amount_cents` is positive for money in.
  """
  def transaction(transaction) do
    %{
      id: transaction.id,
      entry_id: transaction.id,
      name: transaction.name,
      date: transaction.date,
      amount: money(transaction.amount),
      amount_cents: transaction.amount |> cents() |> abs(),
      signed_amount_cents: -cents(transaction.amount),
      amount_decimal: decimal(transaction.amount),
      currency: "USD",
      classification: if(Decimal.negative?(transaction.amount), do: "income", else: "expense"),
      notes: transaction.notes,
      kind: transaction.kind,
      excluded: transaction.excluded,
      split_parent: Map.get(transaction, :split, false),
      account: account_summary(transaction),
      category:
        transaction.category_id &&
          %{
            id: transaction.category_id,
            name: transaction.category_name,
            color: transaction.category_color,
            icon: category_icon()
          },
      merchant: transaction.merchant_name && merchant(transaction.merchant_name),
      tags: [],
      created_at: timestamp(transaction.created_at),
      updated_at: timestamp(transaction.updated_at)
    }
  end

  @doc "Merchants aren't stored on their own, so the id comes from the name."
  def merchant(name),
    do: %{id: DerivedId.from(["merchant", name]), name: name, type: "FamilyMerchant"}
end
