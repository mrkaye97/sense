defmodule SenseWeb.TransactionsExportController do
  @moduledoc "All transactions that match the filters, as a CSV file that the import page can read."
  use SenseWeb, :controller

  alias Sense.{SignIn, Transactions}
  alias Sense.CsvImport.CommaParser
  alias Sense.Transactions.Filters

  @header ~w(Date Name Merchant Amount Category Account Notes Excluded)

  def show(conn, params) do
    user_id = get_session(conn, :user_id)

    if user_id && SignIn.user(user_id) do
      transactions = Transactions.list(user_id, Filters.from_params(params), nil, 0)

      send_download(
        conn,
        {:binary, CommaParser.dump_to_iodata([@header | Enum.map(transactions, &row/1)])},
        filename: "transactions.csv"
      )
    else
      redirect(conn, to: ~p"/sign-in")
    end
  end

  defp row(transaction) do
    [
      Date.to_iso8601(transaction.date),
      transaction.name,
      transaction.merchant_name || "",
      transaction.amount
      |> Decimal.negate()
      |> Decimal.normalize()
      |> Decimal.to_string(:normal),
      transaction.category_name || "",
      transaction.account_name,
      transaction.notes || "",
      if(transaction.excluded, do: "yes", else: "no")
    ]
  end
end
