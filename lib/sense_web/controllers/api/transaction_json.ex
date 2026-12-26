defmodule SenseWeb.Api.TransactionJSON do
  import SenseWeb.Api.Response, only: [money: 1]

  @doc """
  `transaction` comes from `Sense.Transactions.list/4` or
  `Sense.TransactionEditing.get/2`. Amounts are positive for money out, like in
  the database. A merchant's name is also its id, because merchants aren't stored
  on their own.
  """
  def transaction(transaction) do
    %{
      id: transaction.id,
      name: transaction.name,
      date: transaction.date,
      amount: money(transaction.amount),
      amount_decimal: Decimal.to_string(transaction.amount, :normal),
      currency: "USD",
      classification: if(Decimal.negative?(transaction.amount), do: "income", else: "expense"),
      notes: transaction.notes,
      kind: transaction.kind,
      excluded: transaction.excluded,
      split_parent: Map.get(transaction, :split, false),
      account: %{id: transaction.account_id, name: transaction.account_name},
      category:
        transaction.category_id &&
          %{
            id: transaction.category_id,
            name: transaction.category_name,
            color: transaction.category_color
          },
      merchant:
        transaction.merchant_name &&
          %{id: transaction.merchant_name, name: transaction.merchant_name},
      tags: []
    }
  end
end
