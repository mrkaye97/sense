defmodule SenseWeb.Api.TransactionsController do
  use SenseWeb, :controller

  import SenseWeb.Api.{Response, TransactionJSON}

  alias Sense.{TransactionEditing, Transactions}
  alias Sense.Transactions.Filters

  @doc "A split transaction isn't listed, only its parts are."
  def index(conn, params) do
    user_id = conn.assigns.user_id
    {page, page_size} = page_number_and_size(params)

    filters = %{
      Filters.from_params(%{
        "account_id" => params["account_id"],
        "from" => params["start_date"],
        "to" => params["end_date"],
        "type" => params["type"],
        "search" => params["search"]
      })
      | category_id: params["category_ids"]
    }

    count = Transactions.totals(user_id, filters).count
    transactions = Transactions.list(user_id, filters, page_size, (page - 1) * page_size)

    json(conn, %{
      transactions: Enum.map(transactions, &transaction/1),
      pagination: pagination(page, page_size, count)
    })
  end

  def show(conn, %{"id" => id}) do
    with_transaction(conn, id, &json(conn, transaction(&1)))
  end

  def create(conn, %{"transaction" => params}) do
    user_id = conn.assigns.user_id

    with {:ok, amount} <- parse_amount(params),
         {:ok, merchant_name} <- merchant_name(user_id, params["merchant_id"]),
         {:ok, date} <- parse_date(params["date"]),
         {:ok, created} <-
           TransactionEditing.create(user_id, %{
             account_id: params["account_id"],
             name: params["name"],
             date: date,
             amount: amount,
             notes: params["notes"],
             category_id: params["category_id"],
             merchant_name: merchant_name,
             request_id: params["external_id"]
           }) do
      conn |> put_status(:created) |> json(transaction(created))
    else
      {:error, message} -> invalid(conn, message)
    end
  end

  def update(conn, %{"id" => id, "transaction" => params}) do
    with_transaction(conn, id, fn transaction ->
      user_id = conn.assigns.user_id

      with {:ok, changes} <- changes(user_id, params),
           {:ok, updated} <- TransactionEditing.update(user_id, transaction.id, changes) do
        json(conn, transaction(updated))
      else
        {:error, message} -> invalid(conn, message)
      end
    end)
  end

  # A field that isn't sent stays the same. A null or empty one is cleared.
  defp changes(user_id, params) do
    with {:ok, amount} <- changed_amount(params),
         {:ok, merchant} <- changed_merchant(user_id, params) do
      {:ok,
       params
       |> Map.take(["name", "notes", "category_id", "date"])
       |> Map.merge(amount)
       |> Map.merge(merchant)}
    end
  end

  # `TransactionEditing.update/3` takes amounts like its form shows them, positive for money in.
  defp changed_amount(%{"amount" => _} = params) do
    with {:ok, amount} <- parse_amount(params),
         do: {:ok, %{"amount" => amount |> Decimal.negate() |> decimal()}}
  end

  defp changed_amount(_params), do: {:ok, %{}}

  defp changed_merchant(user_id, %{"merchant_id" => id}) do
    with {:ok, name} <- merchant_name(user_id, id), do: {:ok, %{"merchant_name" => name}}
  end

  defp changed_merchant(_user_id, _params), do: {:ok, %{}}

  defp merchant_name(_user_id, id) when id in [nil, ""], do: {:ok, nil}

  defp merchant_name(user_id, id) do
    case Enum.find(Transactions.list_merchant_names(user_id), &(merchant(&1).id == id)) do
      nil -> {:error, "Choose a merchant from the list."}
      name -> {:ok, name}
    end
  end

  defp parse_amount(params) do
    with {:ok, amount} <- TransactionEditing.parse_amount(params["amount"]),
         do: {:ok, in_direction(amount, params["nature"])}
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
