defmodule SenseWeb.Api.CategoriesController do
  use SenseWeb, :controller

  import SenseWeb.Api.Response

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
          parent: category.parent_id && %{id: category.parent_id, name: category.parent_name},
          subcategories_count: Map.get(subcategory_counts, category.id, 0)
        }
      end

    json(conn, %{categories: categories, pagination: single_page(categories)})
  end

  def merchants(conn, _params) do
    json(
      conn,
      for(
        name <- Transactions.list_merchant_names(conn.assigns.user_id),
        do: %{id: name, name: name}
      )
    )
  end

  @doc "Sense has no tags."
  def tags(conn, _params), do: json(conn, [])
end
