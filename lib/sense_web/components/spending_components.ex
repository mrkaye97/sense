defmodule SenseWeb.SpendingComponents do
  use SenseWeb, :html

  import SenseWeb.{CategoryIcon, LineChart}

  alias Sense.Transactions.Filters
  alias SenseWeb.DateRange

  attr :range, DateRange, required: true
  attr :first_date, Date, required: true
  attr :today, Date, required: true
  attr :path_for, :any, required: true, doc: "a function from range params to a path"

  @doc """
  Sends "choose_first_day" with `from`, or "choose_dates" with `from` and `to`.
  """
  def date_range_picker(assigns) do
    ~H"""
    <div class="flex w-full flex-col gap-x-5 gap-y-2 lg:ml-auto lg:w-auto lg:flex-row-reverse lg:items-center">
      <nav aria-label="Report dates" class="flex gap-4">
        <.link
          :for={{kind, label} <- DateRange.kinds()}
          patch={@path_for.(DateRange.params_for_kind(@range, kind))}
          aria-current={kind == @range.kind && "true"}
          class="py-1 text-muted hover:text-text aria-[current=true]:text-text"
        >{label}</.link>
      </nav>
      <.date_range_select
        :if={@range.kind != "custom"}
        id="report-first-day"
        label={String.capitalize(@range.kind)}
        options={DateRange.options(@range.kind, @first_date, @today)}
        selected={@range.from}
      />
      <form
        :if={@range.kind == "custom"}
        id="report-dates"
        phx-change="choose_dates"
        class="flex flex-wrap items-center gap-2"
      >
        <input
          type="date"
          name="from"
          value={@range.from}
          min={@first_date}
          max={@today}
          aria-label="From"
          phx-debounce="500"
          class="field"
        />
        <span class="text-muted">to</span>
        <input
          type="date"
          name="to"
          value={@range.until}
          min={@first_date}
          max={@today}
          aria-label="To"
          phx-debounce="500"
          class="field"
        />
      </form>
    </div>
    """
  end

  attr :range, DateRange, required: true
  attr :compares_with_last_year, :boolean, required: true
  attr :path_for, :any, required: true, doc: "a function from whether to compare with last year"
  attr :class, :string, default: nil

  def compare_with_links(assigns) do
    ~H"""
    <nav aria-label="Compare with" class={["flex gap-4", @class]}>
      <span class="py-1 text-muted">Compare with</span>
      <.link
        :for={{label, last_year} <- [{previous_choice(@range.kind), false}, {"A year earlier", true}]}
        patch={@path_for.(last_year)}
        aria-current={last_year == @compares_with_last_year && "true"}
        class="py-1 text-muted hover:text-text aria-[current=true]:text-text"
      >{label}</.link>
    </nav>
    """
  end

  defp previous_choice("custom"), do: "The days before"
  defp previous_choice(kind), do: "The #{kind} before"

  @doc "Adds what `compare_with_links/1` chose to the range params."
  def compare_params(range_params, true), do: Map.put(range_params, :compare, "last_year")
  def compare_params(range_params, false), do: range_params

  attr :range, DateRange, required: true

  attr :spending, :list,
    required: true,
    doc: "from `Sense.Spending.cumulative_daily_spending/4` or `cumulative_daily_income/3`"

  attr :previous_spending, :list, required: true
  attr :budgeted, Decimal, default: nil
  attr :label, :string, default: "Total spent"

  def spending_comparison_chart(assigns) do
    ~H"""
    <ul class="flex flex-wrap justify-end gap-x-4 text-xs text-muted" aria-hidden="true">
      <li class="flex items-center gap-1.5">
        <span class="w-4 border-t-2 border-accent"></span>{DateRange.label(@range)}
      </li>
      <li class="flex items-center gap-1.5">
        <span class="w-4 border-t-2 border-faint"></span><span class="first-letter:uppercase">{DateRange.previous_label(
          @range
        )}</span>
      </li>
      <li :if={@budgeted} class="flex items-center gap-1.5">
        <span class="w-4 border-t border-dashed border-muted"></span>Budget {money(@budgeted)}
      </li>
    </ul>
    <.line_chart
      id="spending-chart"
      label={"#{@label} by day in #{DateRange.label(@range)}, compared with #{DateRange.previous_label(@range)}"}
      class="h-60"
      includes_zero
      limit={@budgeted}
      x_labels={day_labels(@range)}
      lines={[
        %{points: spending_points(@spending), class: "text-accent"},
        %{points: spending_points(@previous_spending), class: "text-faint"}
      ]}
    />
    """
  end

  # With no labels chosen, the chart shows the first, middle and last date.
  defp day_labels(%{kind: "month"}), do: [{0, "1"}, {9, "10"}, {19, "20"}]
  defp day_labels(%{kind: "custom"}), do: nil

  defp day_labels(%{kind: kind, from: from, to: to}) do
    months_apart = if kind == "year", do: 3, else: 1

    from
    |> Stream.iterate(&Date.shift(&1, month: months_apart))
    |> Enum.take_while(&Date.before?(&1, to))
    |> Enum.map(&{Date.diff(&1, from), Calendar.strftime(&1, "%b")})
  end

  defp spending_points(days) do
    for %{date: date, total: total} <- days,
        do: %{label: short_date(date), value: total, text: money(total)}
  end

  attr :merchants, :list, required: true
  attr :range, DateRange, required: true
  attr :category_id, :string, default: nil

  def top_merchants(assigns) do
    ~H"""
    <.section title="Top merchants">
      <p :if={@merchants == []} class="text-muted">No spending in these dates.</p>
      <ul id="top-merchants">
        <li
          :for={merchant <- @merchants}
          class="clickable-row flex items-baseline justify-between gap-3 py-1.5"
        >
          <.link
            navigate={merchant_path(merchant.name, @range, @category_id)}
            title={merchant.name}
            class="row-link truncate"
          >{merchant.name}</.link>
          <span class="shrink-0">
            <span :if={merchant.transaction_count > 1} class="mr-2 text-xs text-muted">{merchant.transaction_count}×</span>{money(
              merchant.total
            )}
          </span>
        </li>
      </ul>
    </.section>
    """
  end

  defp merchant_path(name, range, category_id) do
    filters = %Filters{
      search: name,
      category_id: category_id,
      from: range.from,
      to: range.until
    }

    ~p"/transactions?#{Filters.to_params(filters)}"
  end

  attr :transaction, :map, required: true

  def transaction_summary(assigns) do
    ~H"""
    <div class="flex justify-between gap-3">
      <div class="min-w-0">
        <button
          type="button"
          phx-click="edit_transaction"
          phx-value-id={@transaction.id}
          title={@transaction.name}
          class="row-link block max-w-full truncate"
        >{@transaction.short_name}</button>
        <p class="truncate text-xs text-muted">
          {Calendar.strftime(@transaction.date, "%b %-d")} · {@transaction.account_name}<span :if={
            @transaction[:pending]
          }> · pending</span>
        </p>
      </div>
      <p>
        {if Decimal.negative?(@transaction.amount),
          do: signed_money(Decimal.negate(@transaction.amount)),
          else: money(@transaction.amount)}
      </p>
    </div>
    """
  end

  attr :range, DateRange, required: true
  attr :total, Decimal, required: true
  attr :previous_total, Decimal, required: true
  attr :more_is_better, :boolean, default: false

  def comparison_figures(assigns) do
    difference = Decimal.sub(assigns.total, assigns.previous_total)

    assigns =
      assign(assigns,
        difference: Decimal.abs(difference),
        is_less: Decimal.negative?(difference),
        is_better:
          Decimal.compare(difference, 0) == if(assigns.more_is_better, do: :gt, else: :lt)
      )

    ~H"""
    <dl id="comparison" class="mb-5 grid gap-x-6 gap-y-4 *:min-h-18 sm:grid-cols-3">
      <.figure label={DateRange.label(@range)} value={money(@total)}>
        <span :if={@range.in_progress}>so far</span>
      </.figure>
      <.figure
        label={DateRange.previous_label(@range)}
        value={money(@previous_total)}
      >
        <span :if={@range.in_progress}>by {DateRange.previous_until_label(@range)}</span>
      </.figure>
      <.figure
        label="Difference"
        value={difference_text(@difference, @is_less)}
        class={@is_better && "text-positive"}
      >
        <span :if={Decimal.positive?(@previous_total)}>
          {percent(@difference, @previous_total)}
        </span>
      </.figure>
    </dl>
    """
  end

  defp difference_text(%Decimal{coef: 0}, _is_less), do: "Same"
  defp difference_text(difference, true), do: "#{money(difference)} less"
  defp difference_text(difference, false), do: "#{money(difference)} more"

  attr :months, :list, required: true

  attr :totals_by_month, :map,
    required: true,
    doc: "by first day, for these months and a year earlier"

  attr :path_for_month, :any, required: true, doc: "a function from a first day to a path"

  def months_of_two_years(assigns) do
    zero = Decimal.new(0)

    rows =
      for month <- assigns.months do
        %{
          month: month,
          total: Map.get(assigns.totals_by_month, month, zero),
          previous: Map.get(assigns.totals_by_month, Date.shift(month, year: -1), zero)
        }
      end

    largest = rows |> Enum.flat_map(&[&1.total, &1.previous]) |> Enum.reduce(zero, &Decimal.max/2)
    assigns = assign(assigns, rows: rows, largest: largest, year: hd(assigns.months).year)

    ~H"""
    <.section title="Month by month">
      <:actions>
        <ul class="flex gap-4 text-xs text-muted" aria-hidden="true">
          <li class="flex items-center gap-1.5">
            <span class="size-2.5 rounded-xs bg-expenses"></span>{@year - 1}
          </li>
          <li class="flex items-center gap-1.5">
            <span class="size-2.5 rounded-xs bg-income"></span>{@year}
          </li>
        </ul>
      </:actions>
      <ul id="months" class="grid grid-cols-12 gap-1 text-center text-xs">
        <li :for={row <- @rows}>
          <div class="group relative flex h-28 gap-0.5 border-b border-line">
            <.bar_tooltip
              title={Calendar.strftime(row.month, "%B")}
              class={tooltip_position(row.month.month)}
              rows={[
                {"bg-expenses", @year - 1, money(row.previous)},
                {"bg-income", @year, money(row.total)}
              ]}
            />
            <.link
              :for={
                {month, amount, bar_class} <- [
                  {Date.shift(row.month, year: -1), row.previous, "ml-auto bg-expenses"},
                  {row.month, row.total, "bg-income"}
                ]
              }
              navigate={@path_for_month.(month)}
              aria-label={"#{month(month)}: #{money(amount)}"}
              class="flex flex-1 items-end hover:bg-raised"
            >
              <span
                class={["w-full max-w-5 rounded-t", bar_class]}
                style={"height: #{amount |> Decimal.max(0) |> percent_of(@largest)}%"}
              ></span>
            </.link>
          </div>
          <p class="mt-1 leading-5">{Calendar.strftime(row.month, "%b")}</p>
          <div class="hidden sm:block" aria-hidden="true">
            <.link
              navigate={@path_for_month.(row.month)}
              tabindex="-1"
              class="block hover:underline"
            >{money(row.total, decimals: 0)}</.link>
            <.link
              navigate={@path_for_month.(Date.shift(row.month, year: -1))}
              tabindex="-1"
              class="block text-muted hover:underline"
            >{money(row.previous, decimals: 0)}</.link>
          </div>
        </li>
      </ul>
    </.section>
    """
  end

  # The first and last months' tooltips would reach past the edge of a phone if centred.
  defp tooltip_position(month) when month <= 3, do: "left-0"
  defp tooltip_position(month) when month >= 10, do: "right-0"
  defp tooltip_position(_month), do: "left-1/2 -translate-x-1/2"

  attr :range, DateRange, required: true
  attr :totals, :map, required: true, doc: "by top-level category id"
  attr :previous_totals, :map, required: true
  attr :categories_by_id, :map, required: true
  attr :compares_with_last_year, :boolean, default: false

  def spending_by_category(assigns) do
    %{totals: totals, previous_totals: previous_totals} = assigns
    zero = Decimal.new(0)

    rows =
      for id <- Enum.uniq(Map.keys(totals) ++ Map.keys(previous_totals)),
          spent = Decimal.max(totals[id] || zero, zero),
          previous = Decimal.max(previous_totals[id] || zero, zero),
          Decimal.positive?(spent) or Decimal.positive?(previous) do
        %{id: id, category: assigns.categories_by_id[id], spent: spent, previous: previous}
      end

    rows = Enum.sort_by(rows, & &1.spent, {:desc, Decimal})
    assigns = assign(assigns, rows: rows, largest: if(rows != [], do: hd(rows).spent))

    ~H"""
    <.section title="Spending by category">
      <:actions>
        <span :if={@range.in_progress} class="hidden text-muted sm:inline">
          Compared with the same days in {DateRange.previous_label(@range)}
        </span>
      </:actions>
      <p :if={@rows == []} class="py-1.5 text-muted">No spending in these dates.</p>
      <table :if={@rows != []} class="w-full sm:table-fixed">
        <thead>
          <tr class="text-muted">
            <th class="pb-1 text-left font-normal">Category</th>
            <th class="hidden w-1/4 md:table-cell lg:hidden xl:table-cell"></th>
            <th class="pb-1 text-right font-normal sm:w-28">Spent</th>
            <th class="hidden pb-1 text-right font-normal whitespace-nowrap sm:table-cell sm:w-30">
              {DateRange.previous_heading(@range)}
            </th>
            <th class="pb-1 text-right font-normal sm:w-28">Change</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={row <- @rows} class="clickable-row">
            <td class="py-1.5 pr-4">
              <.link
                navigate={
                  if(row.id,
                    do:
                      ~p"/categories/#{row.id}?#{compare_params(DateRange.to_params(@range), @compares_with_last_year)}",
                    else: uncategorized_path(@range)
                  )
                }
                class="row-link flex items-center gap-2.5"
              >
                <.category_icon
                  name={row.category && row.category.name}
                  color={row.category && row.category.color}
                />{if row.category, do: row.category.name, else: "Uncategorized"}
              </.link>
            </td>
            <td class="hidden w-1/4 pr-6 md:table-cell lg:hidden xl:table-cell">
              <div
                class="h-1.5 rounded-full bg-faint"
                style={"width: #{percent_of(row.spent, @largest)}%"}
              >
              </div>
            </td>
            <td class="text-right">{money(row.spent)}</td>
            <td class="hidden pl-3 text-right text-muted sm:table-cell">{money(row.previous)}</td>
            <td class="pl-3 text-right text-muted">
              {signed_money(Decimal.sub(row.spent, row.previous))}
            </td>
          </tr>
        </tbody>
      </table>
    </.section>
    """
  end

  def uncategorized_path(range) do
    filters = %Filters{category_id: "uncategorized", from: range.from, to: range.to}
    ~p"/transactions?#{Filters.to_params(filters)}"
  end
end
