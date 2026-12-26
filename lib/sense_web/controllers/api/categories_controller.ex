defmodule SenseWeb.Api.CategoriesController do
  use SenseWeb, :controller

  import SenseWeb.Api.{Response, TransactionJSON}

  alias Sense.{Categories, Transactions}

  def index(conn, params) do
    all = Categories.list(conn.assigns.user_id)
    subcategory_counts = Enum.frequencies_by(all, & &1.parent_id)

    categories =
      for category <- all,
          params["roots_only"] != "true" or category.parent_id == nil,
          params["parent_id"] in [nil, category.parent_id] do
        %{
          id: category.id,
          name: category.name,
          color: category.color,
          icon: category_icon(),
          parent: category.parent_id && %{id: category.parent_id, name: category.parent_name},
          subcategories_count: Map.get(subcategory_counts, category.id, 0)
        }
      end

    {categories, pagination} = page(categories, params)
    json(conn, %{categories: categories, pagination: pagination})
  end

  def merchants(conn, _params) do
    json(
      conn,
      conn.assigns.user_id |> Transactions.list_merchant_names() |> Enum.map(&merchant/1)
    )
  end

  @doc "Sense has no tags."
  def tags(conn, _params), do: json(conn, [])
end
