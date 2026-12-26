defmodule SenseWeb.Api.SplitsController do
  @moduledoc "The id in the path can be the split transaction's or one of its parts'."

  use SenseWeb, :controller

  import SenseWeb.Api.{Response, TransactionJSON}

  alias Sense.{Splits, TransactionEditing}

  def show(conn, %{"id" => id}) do
    with_original(conn, id, &respond_with_split(conn, &1.id))
  end

  def save(conn, %{"id" => id, "split" => %{"splits" => rows}}) do
    with_original(conn, id, fn original ->
      with :ok <- check_not_spread_over_year(original),
           {:ok, parts} <- parse_parts(rows, original.date),
           {:ok, _} <- Splits.split(conn.assigns.user_id, original.id, parts) do
        respond_with_split(conn, original.id)
      else
        {:error, message} -> invalid(conn, message)
      end
    end)
  end

  def delete(conn, %{"id" => id}) do
    with_original(conn, id, fn original ->
      case original.split && Splits.undo_split(original.id) do
        false -> not_split(conn)
        {:ok, _} -> send_resp(conn, :no_content, "")
        {:error, message} -> invalid(conn, message)
      end
    end)
  end

  defp with_original(conn, id, respond) do
    user_id = conn.assigns.user_id

    case TransactionEditing.get(user_id, id) do
      nil -> not_found(conn)
      %{split_from_id: nil} = original -> respond.(original)
      part -> respond.(TransactionEditing.get(user_id, part.split_from_id))
    end
  end

  # The app can't send dates, so saving would move every month's part to one day.
  defp check_not_spread_over_year(original) do
    if Enum.any?(Splits.list_parts(original.id), &(&1.date != original.date)),
      do: {:error, "This charge is spread over a year. Change it on the website."},
      else: :ok
  end

  defp parse_parts(rows, date) do
    Enum.reduce_while(rows, {:ok, []}, fn row, {:ok, parts} ->
      case TransactionEditing.parse_amount(row["amount"]) do
        {:ok, amount} ->
          part = %{
            name: row["name"] || "",
            amount: amount,
            category_id: row["category_id"],
            excluded: row["excluded"] == true,
            date: date
          }

          {:cont, {:ok, parts ++ [part]}}

        error ->
          {:halt, error}
      end
    end)
  end

  defp respond_with_split(conn, original_id) do
    case TransactionEditing.get(conn.assigns.user_id, original_id) do
      %{split: false} ->
        not_split(conn)

      original ->
        parts =
          for part <- Splits.list_parts(original.id),
              do: original |> Map.merge(part) |> Map.put(:split, false) |> transaction()

        json(conn, %{
          transaction_id: original.id,
          amount: money(original.amount),
          amount_decimal: Decimal.to_string(original.amount, :normal),
          currency: "USD",
          children: parts
        })
    end
  end

  # The app recognizes this exact message.
  defp not_split(conn) do
    conn
    |> put_status(:not_found)
    |> json(%{error: "not_found", message: "Transaction is not split"})
  end
end
