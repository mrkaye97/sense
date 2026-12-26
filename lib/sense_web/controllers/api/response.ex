defmodule SenseWeb.Api.Response do
  @moduledoc "Parts of the Sure API's answers that several endpoints share."

  import Phoenix.Controller
  import Plug.Conn

  @maximum_page_size 100

  @doc "The app only understands an ordinary hyphen as a minus sign."
  def money(amount), do: amount |> SenseWeb.Format.money() |> String.replace("−", "-")

  def cents(amount), do: amount |> Decimal.mult(100) |> Decimal.round() |> Decimal.to_integer()

  def decimal(amount), do: Decimal.to_string(amount, :normal)

  @doc "In whole seconds, like Sure sends them."
  def timestamp(time), do: DateTime.truncate(time, :second)

  @doc "Every category has the same icon, because Sense doesn't store one."
  def category_icon, do: "shapes"

  def account_summary(row) do
    %{id: row.account_id, name: row.account_name, account_type: account_type(row.account_type)}
  end

  def account_type(type), do: Macro.underscore(type)

  @doc "The part of the list that the request asks for, and the pagination to send with it."
  def page(items, params) do
    {number, size} = page_number_and_size(params)

    {Enum.slice(items, (number - 1) * size, size), pagination(number, size, length(items))}
  end

  def page_number_and_size(params) do
    size =
      case Integer.parse(params["per_page"] || "") do
        {size, ""} when size in 1..@maximum_page_size -> size
        _ -> @maximum_page_size
      end

    {SenseWeb.PageNumber.from_params(params), size}
  end

  def pagination(number, size, count) do
    %{page: number, per_page: size, total_count: count, total_pages: max(ceil(count / size), 1)}
  end

  @doc "A date from the request, or nil when it's missing or not a date."
  def date(text) do
    case Date.from_iso8601(text || "") do
      {:ok, date} -> date
      {:error, _} -> nil
    end
  end

  def not_found(conn), do: conn |> put_status(:not_found) |> json(%{error: "not_found"})

  def invalid(conn, message),
    do: conn |> put_status(:unprocessable_entity) |> json(%{error: message})
end
