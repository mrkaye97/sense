defmodule SenseWeb.Api.CashFlowController do
  use SenseWeb, :controller

  import SenseWeb.Api.Response

  alias Sense.{Categories, Spending}

  @zero Decimal.new(0)

  def show(conn, %{"start_date" => from, "end_date" => to}) do
    with {:ok, from} <- Date.from_iso8601(from),
         {:ok, to} <- Date.from_iso8601(to) do
      user_id = conn.assigns.user_id

      json(conn, %{
        currency: "USD",
        period: %{start_date: from, end_date: to},
        sankey: graph(Spending.totals_by_category(user_id, from, to), Categories.list(user_id))
      })
    else
      {:error, _} -> invalid(conn, "Enter two dates.")
    end
  end

  @doc "The app only needs to know that months start on the first."
  def family_settings(conn, _params), do: json(conn, %{currency: "USD", month_start_day: 1})

  # The graph the app draws: income categories lead to a center node, which leads to
  # spending categories. Subcategories hang off their parent. Links refer to nodes
  # by index. A category with more money in than out is income, like in
  # `Sense.Spending.monthly_income_and_expenses/3`.
  defp graph(totals, categories) do
    names = Map.new(categories, &{&1.id, &1})

    parents =
      totals
      |> Enum.group_by(
        &{&1.top_level_category_id, &1.top_level_category_id == nil and income?(&1)}
      )
      |> Enum.map(fn {{id, _}, rows} -> %{category_id: id, total: sum(rows), rows: rows} end)
      |> Enum.reject(&Decimal.equal?(&1.total, 0))

    {income, spending} = Enum.split_with(parents, &income?/1)
    income_total = income |> sum() |> Decimal.negate()
    spending_total = sum(spending)

    center = %{id: "cash_flow_node", kind: "cash_flow", name: "Cash Flow"}

    {nodes, links} =
      Enum.reduce(parents, {[center], []}, fn parent, {nodes, links} ->
        parent_index = length(nodes)
        side_total = if income?(parent), do: income_total, else: spending_total

        children =
          for row <- parent.rows,
              row.category_id != parent.category_id,
              not Decimal.equal?(row.total, 0),
              income?(row) == income?(parent),
              do: row

        child_links =
          for {child, index} <- Enum.with_index(children, parent_index + 1),
              do: link(child, index, parent_index)

        {nodes ++
           [node(parent, side_total, names)] ++
           Enum.map(children, &node(&1, Decimal.abs(parent.total), names)),
         links ++ [link(parent, parent_index, 0)] ++ child_links}
      end)

    %{
      income: income_total,
      spending: spending_total,
      net_savings: Decimal.sub(income_total, spending_total),
      nodes: nodes,
      links: links
    }
  end

  defp node(row, whole, names) do
    side = if income?(row), do: "income", else: "expense"
    amount = Decimal.abs(row.total)
    category = names[row.category_id]

    %{
      id: "#{side}_#{row.category_id || "uncategorized"}",
      kind: side,
      name: if(category, do: category.name, else: "Uncategorized"),
      color: category && category.color,
      category_id: row.category_id,
      value: amount,
      percentage: SenseWeb.Format.percent_of(amount, whole)
    }
  end

  # Links point the way the money goes.
  defp link(row, index, toward_center) do
    {source, target} = if income?(row), do: {index, toward_center}, else: {toward_center, index}
    %{source: source, target: target, value: Decimal.abs(row.total)}
  end

  defp income?(row), do: Decimal.negative?(row.total)
  defp sum(rows), do: Enum.reduce(rows, @zero, &Decimal.add(&1.total, &2))
end
