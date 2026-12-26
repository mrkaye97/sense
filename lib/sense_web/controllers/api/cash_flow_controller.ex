defmodule SenseWeb.Api.CashFlowController do
  use SenseWeb, :controller

  import SenseWeb.Api.Response

  alias Sense.{Categories, SignIn, Spending, Today}

  @zero Decimal.new(0)

  @doc "The Flutter app sends two dates. The Swift app sends a month and also wants daily totals."
  def show(conn, %{"start_date" => from, "end_date" => to}) do
    case {date(from), date(to)} do
      {%Date{} = from, %Date{} = to} ->
        json(conn, %{
          currency: "USD",
          period: %{start_date: from, end_date: to},
          sankey: graph(conn.assigns.user_id, from, to)
        })

      _ ->
        invalid(conn, "Enter two dates.")
    end
  end

  def show(conn, params) do
    user = SignIn.user(conn.assigns.user_id)
    today = Today.date(user.id)
    month = Date.beginning_of_month(date(params["month"]) || today)

    if Date.after?(month, today),
      do: invalid(conn, "Choose a month that has started."),
      else: json(conn, month_summary(user, month, today))
  end

  def family_settings(conn, _params) do
    user = SignIn.user(conn.assigns.user_id)

    json(conn, %{
      id: user.id,
      name: nil,
      currency: "USD",
      locale: "en",
      date_format: "%m/%d/%Y",
      country: "US",
      timezone: user.timezone,
      month_start_day: 1,
      moniker: "Family",
      default_account_sharing: "private",
      custom_enabled_currencies: false,
      enabled_currencies: ["USD"],
      created_at: timestamp(user.created_at),
      updated_at: timestamp(user.updated_at)
    })
  end

  @doc "Sense has no insights."
  def insights(conn, _params), do: json(conn, %{insights: []})

  defp month_summary(user, month, today) do
    month_end = Date.end_of_month(month)
    last_day = Enum.min([month_end, today], Date)
    previous_month = Date.shift(month, month: -1)
    previous_month_end = Date.end_of_month(previous_month)

    [%{income: income, expenses: spending}] =
      Spending.monthly_income_and_expenses(user.id, month, last_day)

    current = never_decreasing_daily_spending(user.id, month, last_day)
    previous = never_decreasing_daily_spending(user.id, previous_month, previous_month_end)
    current_total = List.last(current).amount

    compared_day =
      if month == Date.beginning_of_month(today),
        do: Enum.at(previous, today.day - 1) || List.last(previous),
        else: List.last(previous)

    net_savings = Decimal.sub(income, spending)

    %{
      month: month,
      as_of: today,
      time_zone: user.timezone,
      currency: "USD",
      period: %{start_date: month, end_date: last_day},
      income: decimal(income),
      spending: decimal(spending),
      net_savings: decimal(net_savings),
      savings_rate:
        if(Decimal.positive?(income),
          do: net_savings |> SenseWeb.Format.percent_of(income) |> decimal()
        ),
      spending_comparison: %{
        previous_period: %{start_date: previous_month, end_date: previous_month_end},
        current_total: decimal(current_total),
        comparison_total: decimal(compared_day.amount),
        comparison_end_date: compared_day.date,
        delta: current_total |> Decimal.sub(compared_day.amount) |> decimal(),
        current: Enum.map(current, &%{&1 | amount: decimal(&1.amount)}),
        previous: Enum.map(previous, &%{&1 | amount: decimal(&1.amount)})
      },
      sankey: graph(user.id, month, last_day)
    }
  end

  # The Swift app refuses totals that go down, which a refund causes. Taking the refund
  # off the days before it as well keeps the last day's total the same as on the website.
  defp never_decreasing_daily_spending(user_id, from, to) do
    {days, _} =
      user_id
      |> Spending.cumulative_daily_spending(from, to)
      |> Enum.reverse()
      |> Enum.map_reduce(nil, fn day, next_total ->
        amount = if next_total, do: Decimal.min(day.total, next_total), else: day.total
        {%{date: day.date, amount: amount}, amount}
      end)

    Enum.reverse(days)
  end

  # Income categories lead to a center node, which leads to spending categories.
  # Subcategories hang off their parent. Links refer to nodes by index. A category with
  # more money in than out is income, like in `Sense.Spending.monthly_income_and_expenses/3`.
  # The Swift app hides the graph unless as much goes into the center as comes out, so
  # the difference is a node too.
  defp graph(user_id, from, to) do
    categories = Map.new(Categories.list(user_id), &{&1.id, &1})

    parents =
      user_id
      |> Spending.totals_by_category(from, to)
      |> Enum.group_by(
        &{&1.top_level_category_id, &1.top_level_category_id == nil and income?(&1)}
      )
      |> Enum.map(fn {{id, _}, rows} -> %{category_id: id, total: sum(rows), rows: rows} end)
      |> Enum.reject(&Decimal.equal?(&1.total, 0))

    {income, spending} = Enum.split_with(parents, &income?/1)
    income_total = income |> sum() |> Decimal.abs()
    spending_total = sum(spending)
    net_savings = Decimal.sub(income_total, spending_total)
    center_total = Decimal.max(income_total, spending_total)

    center = %{
      id: "cash_flow_node",
      kind: "cash_flow",
      name: "Cash Flow",
      value: decimal(center_total),
      percentage: "100"
    }

    {nodes, links} =
      Enum.reduce(parents, {[center], []}, fn parent, {nodes, links} ->
        parent_index = length(nodes)
        side_total = if income?(parent), do: income_total, else: spending_total
        children = drawable_children(parent)

        child_links =
          for {child, index} <- Enum.with_index(children, parent_index + 1),
              do: link(child, parent.total, index, parent_index)

        {nodes ++
           [node(parent, side_total, categories)] ++
           Enum.map(children, &node(&1, parent.total, categories)),
         links ++ [link(parent, side_total, parent_index, 0)] ++ child_links}
      end)

    {nodes, links} = add_difference({nodes, links}, net_savings, center_total)

    %{
      basis: "net_by_category",
      income: decimal(income_total),
      spending: decimal(spending_total),
      net_savings: decimal(net_savings),
      nodes: if(parents == [], do: [], else: nodes),
      links: links
    }
  end

  # A refund in one subcategory can make the others add up to more than their parent,
  # which can't be drawn.
  defp drawable_children(parent) do
    children =
      for row <- parent.rows,
          row.category_id != parent.category_id,
          not Decimal.equal?(row.total, 0),
          income?(row) == income?(parent),
          do: row

    if Decimal.gt?(Decimal.abs(sum(children)), Decimal.abs(parent.total)), do: [], else: children
  end

  defp add_difference({nodes, links}, net_savings, center_total) do
    if Decimal.equal?(net_savings, 0) do
      {nodes, links}
    else
      surplus? = Decimal.positive?(net_savings)
      index = length(nodes)
      {source, target} = if surplus?, do: {0, index}, else: {index, 0}
      size = size(net_savings, center_total)

      node =
        if surplus?,
          do: %{id: "surplus_node", kind: "surplus", name: "Surplus"},
          else: %{id: "deficit_node", kind: "deficit", name: "Deficit"}

      {nodes ++ [Map.merge(node, size)],
       links ++ [Map.merge(size, %{source: source, target: target})]}
    end
  end

  defp node(row, whole, categories) do
    side = if income?(row), do: "income", else: "expense"
    category = categories[row.category_id]

    Map.merge(size(row.total, whole), %{
      id: "#{side}_#{row.category_id || "uncategorized"}",
      kind: side,
      name: if(category, do: category.name, else: "Uncategorized"),
      color: category && category.color,
      category_id: row.category_id
    })
  end

  # Links point the way the money goes.
  defp link(row, whole, index, toward_center) do
    {source, target} = if income?(row), do: {index, toward_center}, else: {toward_center, index}
    Map.merge(size(row.total, whole), %{source: source, target: target})
  end

  defp size(amount, whole) do
    amount = Decimal.abs(amount)
    percentage = SenseWeb.Format.percent_of(amount, Decimal.abs(whole))
    %{value: decimal(amount), percentage: decimal(percentage)}
  end

  defp income?(row), do: Decimal.negative?(row.total)
  defp sum(rows), do: Enum.reduce(rows, @zero, &Decimal.add(&1.total, &2))
end
