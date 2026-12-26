defmodule SenseWeb.SpendingComponents do
  use SenseWeb, :html

  import SenseWeb.LineChart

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
  attr :spending, :list, required: true, doc: "from `Sense.Spending.cumulative_daily_spending/4`"
  attr :previous_spending, :list, required: true
  attr :budgeted, Decimal, default: nil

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
      label={"Total spent by day in #{DateRange.label(@range)}, compared with #{DateRange.previous_label(@range)}"}
      class="h-60"
      includes_zero
      limit={@budgeted}
      x_labels={day_labels(@range)}
      lines={[
        %{points: Enum.map(@spending, &spending_point/1), class: "text-accent"},
        %{points: Enum.map(@previous_spending, &spending_point/1), class: "text-faint"}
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

  defp spending_point(%{date: date, total: total}),
    do: %{label: short_date(date), value: total, text: money(total)}

  attr :transaction, :map, required: true

  def transaction_summary(assigns) do
    ~H"""
    <div class="flex justify-between gap-3">
      <div class="min-w-0">
        <p class="truncate" title={@transaction.name}>
          <button
            type="button"
            phx-click="edit_transaction"
            phx-value-id={@transaction.id}
            class="cursor-pointer after:absolute after:inset-0"
          >{@transaction.name}</button>
        </p>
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
end
