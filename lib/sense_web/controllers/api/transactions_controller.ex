defmodule SenseWeb.Api.TransactionsController do
  use SenseWeb, :controller

  import SenseWeb.Api.{Response, TransactionJSON}

  alias Sense.{TransactionEditing, Transactions}
  alias Sense.Transactions.Filters
  alias SenseWeb.PageNumber

  @maximum_page_size 100

  @doc "A split transaction isn't listed, only its parts are."
  def index(conn, params) do
    user_id = conn.assigns.user_id
    page = PageNumber.from_params(params)

    page_size =
      case Integer.parse(params["per_page"] || "") do
        {size, ""} when size in 1..@maximum_page_size -> size
        _ -> @maximum_page_size
      end

    filters = %{
      Filters.from_params(%{
        "account_id" => params["account_id"],
        "from" => params["start_date"],
        "to" => params["end_date"]
      })
      | category_id: params["category_ids"]
    }

    count = Transactions.totals(user_id, filters).count
    transactions = Transactions.list(user_id, filters, page_size, (page - 1) * page_size)

    json(conn, %{
      transactions: Enum.map(transactions, &transaction/1),
      pagination: %{
        page: page,
        per_page: page_size,
        total_count: count,
        total_pages: max(ceil(count / page_size), 1)
      }
    })
  end

  def show(conn, %{"id" => id}) do
    with_transaction(conn, id, &json(conn, transaction(&1)))
  end

  def create(conn, %{"transaction" => params}) do
    with {:ok, amount} <- TransactionEditing.parse_amount(params["amount"]),
         {:ok, date} <- parse_date(params["date"]),
         {:ok, created} <-
           TransactionEditing.create(conn.assigns.user_id, %{
             account_id: params["account_id"],
             name: params["name"],
             date: date,
             amount: in_direction(amount, params["nature"]),
             notes: params["notes"],
             category_id: params["category_id"],
             merchant_name: params["merchant_id"],
             request_id: params["external_id"]
           }) do
      conn |> put_status(:created) |> json(transaction(created))
    else
      {:error, message} -> invalid(conn, message)
    end
  end

  # The app's edit screen only changes these fields.
  def update(conn, %{"id" => id, "transaction" => params}) do
    with_transaction(conn, id, fn transaction ->
      changes =
        for {field, app_field} <- [
              {"name", "name"},
              {"notes", "notes"},
              {"category_id", "category_id"},
              {"merchant_name", "merchant_id"}
            ],
            value = params[app_field],
            into: %{},
            do: {field, value}

      case TransactionEditing.update(conn.assigns.user_id, transaction.id, changes) do
        {:ok, updated} -> json(conn, transaction(updated))
        {:error, message} -> invalid(conn, message)
      end
    end)
  end

  def delete(conn, %{"id" => id}) do
    with_transaction(conn, id, fn transaction ->
      case TransactionEditing.delete(conn.assigns.user_id, transaction.id) do
        {:ok, _} -> send_resp(conn, :no_content, "")
        {:error, message} -> invalid(conn, message)
      end
    end)
  end

  defp with_transaction(conn, id, respond) do
    case TransactionEditing.get(conn.assigns.user_id, id) do
      nil -> not_found(conn)
      transaction -> respond.(transaction)
    end
  end

  defp in_direction(amount, "income"), do: amount |> Decimal.abs() |> Decimal.negate()
  defp in_direction(amount, "expense"), do: Decimal.abs(amount)
  defp in_direction(amount, _), do: amount

  defp parse_date(text) do
    case Date.from_iso8601(text || "") do
      {:ok, date} -> {:ok, date}
      {:error, _} -> {:error, "Enter a date."}
    end
  end
end
