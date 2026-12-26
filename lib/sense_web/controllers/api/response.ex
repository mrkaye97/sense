defmodule SenseWeb.Api.Response do
  @moduledoc "Parts of the Sure API's answers that several endpoints share."

  import Phoenix.Controller
  import Plug.Conn

  @doc "The app only understands an ordinary hyphen as a minus sign."
  def money(amount), do: amount |> SenseWeb.Format.money() |> String.replace("−", "-")

  def cents(amount), do: amount |> Decimal.mult(100) |> Decimal.round() |> Decimal.to_integer()

  @doc "For lists that are short enough to always send whole."
  def single_page(items) do
    count = length(items)
    %{page: 1, per_page: max(count, 1), total_count: count, total_pages: 1}
  end

  def not_found(conn), do: conn |> put_status(:not_found) |> json(%{error: "not_found"})

  def invalid(conn, message),
    do: conn |> put_status(:unprocessable_entity) |> json(%{error: message})
end
