defmodule SenseWeb.RetirementLive do
  use SenseWeb, :live_view

  import SenseWeb.LineChart

  alias Phoenix.LiveView.AsyncResult
  alias Sense.{BalanceHistory, Retirement, RetirementSimulation, Spending, Today}

  @new_stream %{
    id: nil,
    kind: "expense",
    name: "",
    annual_amount: nil,
    start_year: nil,
    end_year: nil,
    indexed: true,
    uncertain: false
  }

  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: "Retirement",
       today: Today.date(socket.assigns.user_id),
       spend_less: %{"amount" => "500", "direction" => "less"}
     )
     |> load()}
  end

  def handle_event("edit_settings", _params, socket) do
    {:noreply, assign(socket, editing: :settings, error: nil)}
  end

  def handle_event("new_stream", _params, socket) do
    {:noreply, assign(socket, editing: @new_stream, error: nil)}
  end

  def handle_event("edit_stream", %{"id" => id}, socket) do
    stream = Enum.find(socket.assigns.plan_streams, &(&1.id == id))
    {:noreply, assign(socket, editing: stream, error: nil)}
  end

  def handle_event("cancel", _params, socket) do
    {:noreply, assign(socket, editing: nil, error: nil)}
  end

  def handle_event("save_settings", params, socket) do
    {:noreply, show_result(socket, Retirement.save_settings(socket.assigns.plan.id, params))}
  end

  def handle_event("save_stream", params, socket) do
    %{plan: plan, editing: editing, today: today} = socket.assigns

    {:noreply, show_result(socket, Retirement.save_stream(plan.id, editing.id, params, today))}
  end

  def handle_event("delete_stream", %{"id" => id}, socket) do
    Retirement.delete_stream(socket.assigns.plan.id, id)
    {:noreply, load(socket)}
  end

  def handle_event("change_spending", params, socket) do
    {:noreply, assign(socket, spend_less: Map.take(params, ["amount", "direction"]))}
  end

  defp show_result(socket, {:ok, _}), do: load(socket)
  defp show_result(socket, {:error, message}), do: assign(socket, error: message)

  defp load(socket) do
    today = socket.assigns.today
    plan = Retirement.get_plan(socket.assigns.user_id)
    streams = Retirement.list_streams(plan.id)
    accounts = Retirement.list_accounts(plan.id)
    start = Retirement.starting_point(plan, streams, Retirement.total_savings(accounts), today)
    simulation_plan = Retirement.simulation_plan(plan, streams, start, today)

    last_spending_year =
      simulation_plan && RetirementSimulation.last_spending_year(simulation_plan)

    earliest_year =
      if last_spending_year,
        do: RetirementSimulation.earliest_retirement_year(simulation_plan, plan.success_target)

    # With no year that works, the forecast shows retiring as late as possible.
    retirement_year =
      cond do
        last_spending_year == nil -> nil
        plan.mode == "fire" -> earliest_year || last_spending_year
        plan.retirement_year -> max(plan.retirement_year, today.year)
        true -> nil
      end

    socket
    |> assign(
      plan: plan,
      plan_streams: streams,
      accounts: accounts,
      start: start,
      editing: nil,
      error: nil,
      missing: missing(plan, simulation_plan, last_spending_year, retirement_year),
      earliest_year: earliest_year,
      retirement_year: retirement_year,
      simulation_plan: simulation_plan,
      months: last_twelve_months(plan.user_id, today),
      years: []
    )
    |> assign_forecast(simulation_plan, retirement_year)
  end

  defp assign_forecast(socket, _simulation_plan, nil), do: socket

  defp assign_forecast(socket, simulation_plan, retirement_year) do
    %{plan: plan, start: start} = socket.assigns

    first_date = BalanceHistory.first_date(plan.user_id) || simulation_plan.as_of

    plans_with_uncertain_entry =
      Retirement.simulation_plans_with_uncertain_entry(
        plan,
        socket.assigns.plan_streams,
        start,
        simulation_plan.as_of
      )

    plans_by_quarter =
      Retirement.simulation_plans_by_quarter(
        plan,
        socket.assigns.plan_streams,
        first_date,
        simulation_plan.as_of
      )

    inputs = %{
      plan: simulation_plan,
      retirement_year: retirement_year,
      yearly_income: start.all_yearly_income,
      savings_rate: start.savings_rate,
      target: plan.success_target,
      compared_plans: Map.merge(plans_with_uncertain_entry, plans_by_quarter)
    }

    cached_chances = RetirementSimulation.cached_chances(inputs)

    socket
    |> assign(
      years: RetirementSimulation.years(simulation_plan, retirement_year),
      years_if_never_retiring:
        RetirementSimulation.years(simulation_plan, plan.birth_year + plan.end_age + 1),
      history:
        if(not Date.after?(Date.shift(first_date, year: 1), simulation_plan.as_of),
          do:
            Retirement.savings_and_forecast(
              plan,
              socket.assigns.plan_streams,
              retirement_year,
              simulation_plan.as_of
            )
        ),
      quarters: plans_by_quarter |> Map.keys() |> Enum.sort({:desc, Date}),
      returns_and_savings_rates: RetirementSimulation.returns_and_savings_rates(inputs),
      chances_are_current: cached_chances != nil
    )
    |> assign(if(cached_chances, do: %{chances: AsyncResult.ok(cached_chances)}, else: %{}))
    |> assign_async(:chances, fn -> {:ok, %{chances: RetirementSimulation.chances(inputs)}} end)
  end

  defp last_twelve_months(user_id, today) do
    this_month = Date.beginning_of_month(today)

    Spending.monthly_income_and_spending_for_plan(
      user_id,
      Date.shift(this_month, month: -12),
      Date.add(this_month, -1)
    )
  end

  defp missing(plan, simulation_plan, last_spending_year, retirement_year) do
    cond do
      plan.birth_year == nil ->
        "Add your year of birth in the settings to see your plan."

      simulation_plan == nil ->
        "Your year of birth and the age you plan to leave no years to plan."

      last_spending_year == nil ->
        "Add the spending your retirement has to pay for."

      retirement_year == nil ->
        "Add the year you want to retire in the settings."

      true ->
        nil
    end
  end

  defp outcome(%{mode: "fire"} = plan, _years, _retirement_year, nil),
    do: "No retirement year has a #{share(plan.success_target)} chance to last to #{plan.end_age}"

  defp outcome(%{mode: "fire"} = plan, _years, retirement_year, _earliest_year),
    do: "You could retire in #{year_and_age(retirement_year, plan)}"

  defp outcome(plan, years, retirement_year, _earliest_year) do
    case Enum.find(years, & &1.runs_out) do
      nil -> "Retiring in #{retirement_year}, the money lasts to #{plan.end_age}"
      year -> "Retiring in #{retirement_year}, the money runs out at #{year.age}"
    end
  end

  defp milestones(start, years) do
    RetirementSimulation.milestones(start.assets, years, start.independence_number)
  end

  defp dollars(amount) when is_float(amount), do: amount |> Decimal.from_float() |> dollars()
  defp dollars(amount), do: money(amount, decimals: 0)

  defp share(value), do: String.replace("#{round(value * 100)}%", "-", "−")

  defp percent_value(nil), do: ""

  defp percent_value(rate),
    do:
      rate
      |> Decimal.from_float()
      |> Decimal.mult(100)
      |> Decimal.normalize()
      |> Decimal.to_string(:normal)

  defp spending_parts(%{yearly_spending_added_for_good: added} = start) when added > 0,
    do:
      "(#{dollars(start.yearly_spending)} spent in the last 12 months + #{dollars(added)} below)"

  defp spending_parts(start), do: "#{dollars(start.yearly_spending)} spent in the last 12 months"

  defp income_parts(start) do
    for {amount, source} <- [
          {start.yearly_income, "income"},
          {start.yearly_paycheck_contributions, "paycheck contributions"},
          {start.yearly_income_in_plan, "in the plan below"}
        ],
        amount > 0 do
      "#{dollars(amount)} #{source}"
    end
    |> Enum.join(" + ")
  end

  defp return_after_inflation(plan),
    do: Float.round(((1 + plan.expected_annual_return) / (1 + plan.inflation_rate) - 1) * 100, 1)

  defp stream_years(%{kind: "one_off"} = stream), do: "once, in #{stream.start_year}"

  defp stream_years(%{start_year: year, end_year: year}) when year != nil, do: "in #{year}"

  defp stream_years(stream),
    do: "#{stream.start_year || "now"} to #{stream.end_year || "end of plan"}"

  defp stream_kind("expense"), do: "Spending"
  defp stream_kind("income"), do: "Income"
  defp stream_kind("one_off"), do: "One-off spending"

  defp chart_point(year) do
    value = Decimal.from_float(year.value_in_todays_money)
    %{label: "#{year.year}, age #{year.age}", value: value, text: money(value, decimals: 0)}
  end

  def render(assigns) do
    ~H"""
    <Layouts.app current_page={:retirement}>
      <.page_header title={@missing || outcome(@plan, @years, @retirement_year, @earliest_year)}>
        <:actions>
          <button type="button" phx-click="edit_settings" class="button">Settings</button>
        </:actions>
      </.page_header>

      <.settings_form
        :if={@editing == :settings}
        plan={@plan}
        accounts={@accounts}
        start={@start}
        error={@error}
      />

      <dl class="mb-7 flex flex-wrap gap-x-8 gap-y-4">
        <.figure label="Cash and investments in the plan" value={dollars(@start.assets)} />
        <.figure
          label="Financial independence number"
          value={dollars(@start.independence_number)}
        >
          {spending_parts(@start)} ÷ {percent_value(@plan.safe_withdrawal_rate)}%
        </.figure>
        <.figure
          label="Savings rate"
          value={share(@start.savings_rate)}
        >
          of {dollars(@start.all_yearly_income)} a year
          <span :if={@start.all_yearly_income > @start.yearly_income} class="block">
            {income_parts(@start)}
          </span>
        </.figure>
      </dl>

      <div :if={@years != []} class="grid gap-x-12 gap-y-9 lg:grid-cols-3">
        <.section title="Savings at the end of each year, in today's money" class="lg:col-span-2">
          <.line_chart
            id="retirement-chart"
            label="Savings at the end of each year, in today's money"
            class="h-60"
            includes_zero
            lines={[%{points: Enum.map(@years, &chart_point/1), class: "text-accent"}]}
          />
        </.section>
        <.section
          :if={@start.independence_number > 0}
          title="Share of your financial independence number"
        >
          <p class="mb-1 text-muted">If you keep working and saving like now.</p>
          <dl>
            <div
              :for={{share, reached} <- milestones(@start, @years_if_never_retiring)}
              class="flex justify-between py-1.5"
            >
              <dt>{share(share)}</dt>
              <dd class="text-muted">
                {case reached do
                  :reached -> "Reached"
                  nil -> "Not within the plan"
                  year -> "#{year}, at #{year - @plan.birth_year}"
                end}
              </dd>
            </div>
          </dl>
        </.section>
        <.section title="Chance that the money lasts" class="lg:col-span-3">
          <:actions>
            <span role="status" class="text-muted">{simulation_status(@chances, @chances_are_current)}</span>
          </:actions>
          <div class="-mt-1 mb-3 h-0.5 overflow-hidden rounded-full">
            <div :if={simulation_status(@chances, @chances_are_current)} class="h-full bg-line">
              <div class="h-full w-2/5 bg-accent motion-safe:animate-move-across"></div>
            </div>
          </div>
          <p :if={@chances.failed} class="py-2 text-negative">The simulation failed.</p>
          <.chances
            :if={!@chances.failed}
            chances={@chances.result}
            returns_and_savings_rates={@returns_and_savings_rates}
            plan={@plan}
            retirement_year={@retirement_year}
            earliest_year={@earliest_year}
            class={@chances.ok? && simulation_status(@chances, @chances_are_current) && "opacity-45"}
          />
        </.section>
        <.uncertain_entries
          :if={Enum.any?(@plan_streams, & &1.uncertain)}
          streams={Enum.filter(@plan_streams, & &1.uncertain)}
          earliest_year={@earliest_year}
          chances={@chances.result}
          plan={@plan}
        />
      </div>

      <div :if={@years != []} class="mt-9 grid gap-x-12 gap-y-9 lg:grid-cols-2">
        <.savings_and_forecast :if={@history && @history.forecast} history={@history} />
        <.savings_rates months={@months} planned={@start.savings_rate} />
        <.changed_spending
          spend_less={@spend_less}
          simulation_plan={@simulation_plan}
          earliest_year={@earliest_year}
          plan={@plan}
        />
        <.earliest_year_by_quarter
          :if={@quarters != []}
          quarters={@quarters}
          chances={@chances.result}
          plan={@plan}
        />
      </div>

      <.section title="Spending and income in the plan" class="mt-9">
        <:actions>
          <button type="button" phx-click="new_stream" class="accent-link">Add</button>
        </:actions>
        <.stream_form
          :if={is_map(@editing) and @editing.id == nil}
          stream={@editing}
          error={@error}
        />
        <ul>
          <li
            :if={@start.yearly_spending > 0}
            id="living-costs"
            class="flex flex-wrap items-baseline gap-x-4 py-1.5"
          >
            <span>Living costs</span>
            <span class="text-muted">What you spent in the last 12 months, once you retire</span>
            <span class="ml-auto">{dollars(@start.yearly_spending)}</span>
          </li>
          <li
            :if={@plan.income_after_retiring}
            id="income-after-retiring"
            class="flex flex-wrap items-baseline gap-x-4 py-1.5"
          >
            <span>Work after retiring</span>
            <span class="text-muted">
              Income, from when you retire to {@plan.income_after_retiring_until || "end of plan"}
            </span>
            <span class="ml-auto">{dollars(@plan.income_after_retiring)}</span>
            <button type="button" phx-click="edit_settings" class="button-link">Edit</button>
          </li>
          <li :for={stream <- @plan_streams}>
            <.stream_form
              :if={is_map(@editing) and @editing.id == stream.id}
              stream={stream}
              error={@error}
            />
            <div
              :if={not is_map(@editing) or @editing.id != stream.id}
              class="flex flex-wrap items-baseline gap-x-4 py-1.5"
            >
              <span>{stream.name}</span>
              <span class="text-muted">
                {stream_kind(stream.kind)}, {stream_years(stream)}{if !stream.indexed,
                  do: ", doesn't rise with inflation"}{if stream.uncertain,
                  do: ", uncertain"}
              </span>
              <span class="ml-auto">{dollars(stream.annual_amount)}</span>
              <button
                type="button"
                phx-click="edit_stream"
                phx-value-id={stream.id}
                class="button-link"
              >Edit</button>
            </div>
          </li>
        </ul>
      </.section>

      <details :if={@years != []} class="mt-9">
        <summary class="button-link">Year by year</summary>
        <div class="mt-1 overflow-x-auto">
          <table class="w-full">
            <thead>
              <tr class="text-right text-muted">
                <th class="text-left font-normal">Year</th>
                <th class="pl-3 font-normal">Age</th>
                <th class="pl-3 font-normal">Paid in</th>
                <th class="pl-3 font-normal">Taken out</th>
                <th class="pl-3 font-normal">Growth</th>
                <th class="pl-3 font-normal">End of year</th>
                <th class="pl-3 font-normal">In today's money</th>
              </tr>
            </thead>
            <tbody>
              <tr
                :for={year <- @years}
                class={["text-right", year.runs_out && "text-negative"]}
              >
                <td class="py-1.5 text-left">
                  {year.year}
                  <span :if={year.year == @retirement_year} class="ml-1 text-muted">retired</span>
                </td>
                <td class="pl-3">{year.age}</td>
                <td class="pl-3">{dollars(year.paid_in)}</td>
                <td class="pl-3">{dollars(year.taken_out)}</td>
                <td class="pl-3">{dollars(year.growth)}</td>
                <td class="pl-3">{dollars(year.value)}</td>
                <td class="pl-3">{dollars(year.value_in_todays_money)}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </details>
    </Layouts.app>
    """
  end

  attr :streams, :list, required: true
  attr :earliest_year, :integer, required: true
  attr :chances, :map, required: true
  attr :plan, :map, required: true

  defp uncertain_entries(assigns) do
    ~H"""
    <.section title="If something uncertain happens" class="lg:col-span-3">
      <p class="mb-2 text-muted">
        The rest of this page leaves these out. Each row adds only that one to the plan.
      </p>
      <div class="overflow-x-auto">
        <table id="uncertain-entries" class="w-full">
          <thead>
            <tr class="text-right text-muted">
              <th class="text-left font-normal">Added to the plan</th>
              <th class="pl-3 font-normal">
                Earliest year with a {share(@plan.success_target)} chance
              </th>
            </tr>
          </thead>
          <tbody>
            <tr class="text-right">
              <td class="py-1.5 text-left">Nothing</td>
              <td class="whitespace-nowrap pl-3">{year_and_age(@earliest_year, @plan)}</td>
            </tr>
            <tr :for={stream <- @streams} class="text-right">
              <td class="py-1.5 text-left">
                {stream.name}
                <span class="text-muted">{dollars(stream.annual_amount)}, {stream_years(stream)}</span>
              </td>
              <td class="whitespace-nowrap pl-3">
                <.simulated_year chances={@chances} key={stream.id} plan={@plan} />
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </.section>
    """
  end

  attr :chances, :map, required: true
  attr :key, :any, required: true, doc: "one of the `compared_plans` that were simulated"
  attr :plan, :map, required: true

  defp simulated_year(%{chances: chances, key: key} = assigns) do
    case chances do
      %{earliest_year_of_compared_plans: %{^key => year}} ->
        assigns = assign(assigns, year: year)
        ~H"{year_and_age(@year, @plan)}"

      _ ->
        ~H|<.placeholder class="h-4 w-20" />|
    end
  end

  defp year_and_age(nil, _plan), do: "None"
  defp year_and_age(year, plan), do: "#{year}, at #{year - plan.birth_year}"

  attr :history, :map, required: true, doc: "from `Sense.Retirement.savings_and_forecast/4`"

  defp savings_and_forecast(assigns) do
    %{savings: savings, forecast: forecast} = assigns.history

    assigns =
      assign(assigns,
        savings: savings,
        forecast: Enum.zip_with(savings, forecast, &%{date: &1.date, value: &2}),
        ahead_by: List.last(savings).value - List.last(forecast)
      )

    ~H"""
    <.section title="The last year, compared with the plan">
      <p id="ahead-of-plan" class="text-2xl">
        {dollars(abs(@ahead_by))} {if @ahead_by < 0, do: "behind", else: "ahead"}
      </p>
      <p class="text-muted">
        These settings a year ago would have forecast {dollars(List.last(@forecast).value)} by now. You have {dollars(
          List.last(@savings).value
        )}.
      </p>
      <.line_chart
        id="savings-and-forecast-chart"
        label="Savings over the last year, and what the plan would have forecast"
        class="h-44"
        lines={[
          %{points: Enum.map(@savings, &dated_point(&1, "saved")), class: "text-accent"},
          %{points: Enum.map(@forecast, &dated_point(&1, "forecast")), class: "text-faint"}
        ]}
      />
    </.section>
    """
  end

  defp dated_point(%{date: date, value: value}, kind) do
    %{
      label: short_date(date),
      value: Decimal.from_float(value),
      text: "#{dollars(value)} #{kind}"
    }
  end

  attr :months, :list, required: true
  attr :planned, :float, required: true

  defp savings_rates(assigns) do
    income = assigns.months |> Enum.map(&Decimal.to_float(&1.income)) |> Enum.sum()
    spending = assigns.months |> Enum.map(&Decimal.to_float(&1.spending)) |> Enum.sum()

    assigns =
      assign(assigns,
        saved: if(income > 0, do: (income - spending) / income),
        rates:
          for %{month: month, income: income, spending: spending} <- assigns.months do
            rate =
              if Decimal.positive?(income),
                do: income |> Decimal.sub(spending) |> Decimal.div(income) |> Decimal.to_float()

            %{month: month, income: income, spending: spending, rate: rate}
          end
      )

    ~H"""
    <.section title="Share of income saved">
      <p id="share-saved" class="text-2xl">{if @saved, do: share(@saved), else: "–"}</p>
      <p class="text-muted">
        over the last 12 months. The plan uses {share(@planned)}, marked with a line.
      </p>
      <ul class="mt-4 grid grid-cols-12 gap-1 text-center text-xs">
        <li :for={{row, index} <- Enum.with_index(@rates)}>
          <div class="group relative flex h-32 items-end border-b border-line hover:bg-raised">
            <.bar_tooltip
              title={month(row.month)}
              class={
                cond do
                  index < 3 -> "left-0"
                  index > 8 -> "right-0"
                  true -> "left-1/2 -translate-x-1/2"
                end
              }
              rows={[
                {"bg-income", "Income", money(row.income)},
                {"bg-expenses", "Spending", money(row.spending)}
              ]}
            />
            <div
              :if={row.rate && row.rate > 0}
              class="mx-auto w-full max-w-5 rounded-t bg-income"
              style={"height: #{bar_height(row.rate)}%"}
            >
            </div>
            <div
              class="absolute -inset-x-0.5 border-t border-dashed border-muted"
              style={"bottom: #{bar_height(@planned)}%"}
            >
            </div>
          </div>
          <p class="mt-1 leading-5">{Calendar.strftime(row.month, "%b")}</p>
          <p class={[
            "hidden sm:block",
            if((row.rate || 0) < 0, do: "text-negative", else: "text-muted")
          ]}>
            {if row.rate, do: share(max(row.rate, -9.99)), else: "–"}
          </p>
        </li>
      </ul>
      <p class="mt-2 text-xs text-muted">
        This leaves out anything taken from your pay before it reaches you.
      </p>
    </.section>
    """
  end

  defp bar_height(rate), do: rate |> max(0.0) |> min(1.0) |> Kernel.*(100) |> Float.round(1)

  attr :spend_less, :map, required: true
  attr :simulation_plan, :map, required: true
  attr :earliest_year, :integer, required: true
  attr :plan, :map, required: true

  defp changed_spending(assigns) do
    %{simulation_plan: simulation_plan, spend_less: %{"amount" => text, "direction" => direction}} =
      assigns

    monthly =
      case Sense.TransactionEditing.parse_amount(text) do
        {:ok, amount} -> Decimal.to_float(amount)
        _ -> 0.0
      end

    yearly_amount = monthly * if(direction == "more", do: -12, else: 12)

    assigns =
      assign(assigns,
        changed:
          simulation_plan
          |> RetirementSimulation.spend_less(yearly_amount)
          |> RetirementSimulation.earliest_retirement_year(assigns.plan.success_target)
      )

    ~H"""
    <.section title="If you spent a different amount">
      <form
        id="change-spending"
        phx-change="change_spending"
        phx-submit="change_spending"
        class="flex flex-wrap items-center gap-2"
      >
        Spending $<input
          name="amount"
          value={@spend_less["amount"]}
          inputmode="decimal"
          phx-debounce="300"
          aria-label="Amount a month"
          class="field w-20 text-right"
        />
        <select name="direction" aria-label="Less or more" class="field w-20">
          <option value="less" selected={@spend_less["direction"] == "less"}>less</option>
          <option value="more" selected={@spend_less["direction"] == "more"}>more</option>
        </select>
        a month
      </form>
      <p id="changed-retirement-year" class="mt-3 text-2xl">
        {if @changed, do: year_and_age(@changed, @plan), else: "No year works"}
      </p>
      <p class="text-muted">
        {years_sooner(@earliest_year, @changed)} Living costs in retirement change by the same amount.
      </p>
    </.section>
    """
  end

  defp years_sooner(nil, nil), do: "No year works either way."
  defp years_sooner(nil, _changed), do: "Without the change, no year works."
  defp years_sooner(now, nil), do: "Without the change, it's #{now}."
  defp years_sooner(same, same), do: "The year stays the same."

  defp years_sooner(now, changed) do
    years = abs(now - changed)

    "#{years} #{if years == 1, do: "year", else: "years"} #{if changed < now, do: "sooner", else: "later"} than #{now}."
  end

  attr :quarters, :list, required: true
  attr :chances, :map, required: true
  attr :plan, :map, required: true

  defp earliest_year_by_quarter(assigns) do
    ~H"""
    <.section title="How the earliest year has moved">
      <p class="mb-1 text-muted">
        The earliest year with a {share(@plan.success_target)} chance, with today's settings and your savings and spending then.
      </p>
      <dl>
        <div :for={date <- @quarters} class="flex justify-between py-1.5">
          <dt>{short_date(date)}</dt>
          <dd class="text-muted">
            <.simulated_year chances={@chances} key={date} plan={@plan} />
          </dd>
        </div>
      </dl>
    </.section>
    """
  end

  defp simulation_status(_chances, true), do: nil
  defp simulation_status(%{loading: nil}, false), do: nil
  defp simulation_status(%{ok?: true}, false), do: "Updating…"

  defp simulation_status(_chances, false),
    do: "Running #{whole_number(RetirementSimulation.paths())} simulations…"

  attr :chances, :map, required: true, doc: "nil until the first simulation is done"
  attr :returns_and_savings_rates, :list, required: true
  attr :plan, :map, required: true
  attr :retirement_year, :integer, required: true
  attr :earliest_year, :integer, required: true
  attr :class, :any, default: nil

  defp chances(assigns) do
    assigns = assign(assigns, target: assigns.plan.success_target)

    ~H"""
    <div class={["grid gap-x-12 gap-y-4 lg:grid-cols-2", @class]}>
      <dl class="space-y-4">
        <.figure
          label={"Retiring in #{@retirement_year}"}
          value={if @chances, do: share(@chances.success), else: placeholder(%{class: "h-5 w-14"})}
        >
          {"of #{whole_number(RetirementSimulation.paths())} simulations, with yearly returns varying by #{percent_value(@plan.return_volatility)}%"}
        </.figure>
        <.figure
          label="The same returns with the worst years right after retiring"
          value={
            if @chances,
              do: share(@chances.worst_years_first),
              else: placeholder(%{class: "h-5 w-14"})
          }
        />
        <.figure
          :if={@plan.mode == "traditional"}
          label={"Earliest year with a #{share(@target)} chance"}
          value={year_and_age(@earliest_year, @plan)}
        />
      </dl>
      <table class="self-start">
        <caption class="text-left text-muted">
          Retiring in {@retirement_year}, by yearly return and savings rate
        </caption>
        <thead>
          <tr class="text-right text-muted">
            <th class="text-left font-normal">Return</th>
            <th :for={rate <- elem(hd(@returns_and_savings_rates), 1)} class="font-normal">
              Save {share(rate)}
            </th>
          </tr>
        </thead>
        <tbody :if={@chances == nil}>
          <tr
            :for={{annual_return, savings_rates} <- @returns_and_savings_rates}
            class="text-right"
          >
            <th class="py-1.5 text-left font-normal text-muted">{share(annual_return)}</th>
            <td :for={_ <- savings_rates}><.placeholder class="h-3 w-8" /></td>
          </tr>
        </tbody>
        <tbody :if={@chances}>
          <tr
            :for={{annual_return, chances} <- @chances.by_return_and_savings}
            class="text-right"
          >
            <th class="py-1.5 text-left font-normal text-muted">{share(annual_return)}</th>
            <td :for={{_, chance} <- chances} class={chance >= @target && "text-positive"}>
              {share(chance)}
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  attr :class, :string, required: true

  defp placeholder(assigns) do
    ~H"""
    <span class={["inline-block rounded bg-line align-middle motion-safe:animate-pulse", @class]}></span>
    """
  end

  attr :plan, :map, required: true
  attr :accounts, :list, required: true
  attr :start, :map, required: true
  attr :error, :string, required: true

  defp settings_form(assigns) do
    ~H"""
    <form
      id="retirement-settings"
      phx-submit="save_settings"
      class="mb-9 max-w-2xl space-y-4"
    >
      <div class="grid gap-3 sm:grid-cols-3">
        <label class="sm:col-span-2">
          <span class="block text-muted">Retire</span>
          <select name="mode" class="field w-full">
            <option value="fire" selected={@plan.mode == "fire"}>
              As soon as there's a {share(@plan.success_target)} chance the money lasts
            </option>
            <option value="traditional" selected={@plan.mode == "traditional"}>
              In the year below
            </option>
          </select>
        </label>
        <.input label="Retirement year" name="retirement_year" value={@plan.retirement_year} />
        <.input
          label="Then keep earning, $ a year after tax"
          name="income_after_retiring"
          value={
            @plan.income_after_retiring &&
              Decimal.to_string(Decimal.normalize(@plan.income_after_retiring), :normal)
          }
          placeholder="Nothing"
          class="sm:col-span-2"
        />
        <.input
          label="Until the end of year"
          name="income_after_retiring_until"
          value={@plan.income_after_retiring_until}
          placeholder="End of plan"
        />
        <.input label="Year of birth" name="birth_year" value={@plan.birth_year} />
        <.input label="Plan to age" name="end_age" value={@plan.end_age} />
        <.input
          label="Savings rate, %"
          name="savings_rate"
          value={percent_value(@plan.savings_rate)}
          placeholder="What you save now"
        />
        <.input
          label="Return per year, %"
          name="expected_annual_return"
          value={percent_value(@plan.expected_annual_return)}
        />
        <.input
          label="Inflation, %"
          name="inflation_rate"
          value={percent_value(@plan.inflation_rate)}
        />
        <.input
          label="Withdrawal rate, %"
          name="safe_withdrawal_rate"
          value={percent_value(@plan.safe_withdrawal_rate)}
        />
        <.input
          label="How much returns vary, %"
          name="return_volatility"
          value={percent_value(@plan.return_volatility)}
        />
        <.input
          label="Chance to aim for, %"
          name="success_target"
          value={percent_value(@plan.success_target)}
        />
      </div>
      <fieldset>
        <legend class="text-muted">
          Accounts the plan draws on. With none chosen, it uses all of them.
        </legend>
        <label :for={account <- @accounts} class="mr-4 inline-flex items-center gap-1.5">
          <input type="checkbox" name="account_ids[]" value={account.id} checked={account.chosen} />
          {account.name}
        </label>
      </fieldset>
      <p class="text-muted">
        The return is before inflation. The saved settings come to {return_after_inflation(@plan)}% a year after it. Amounts are before tax.
      </p>
      <div class="flex items-center gap-2">
        <button class="button-primary">Save</button>
        <button type="button" phx-click="cancel" class="button">Cancel</button>
        <.error_message message={@error} />
      </div>
    </form>
    """
  end

  attr :stream, :map, required: true
  attr :error, :string, required: true

  defp stream_form(assigns) do
    ~H"""
    <form id="stream-form" phx-submit="save_stream" class="flex flex-wrap items-end gap-2 py-2">
      <label>
        <span class="block text-muted">Type</span>
        <select name="kind" class="field w-40">
          <option
            :for={kind <- ~w(expense income one_off)}
            value={kind}
            selected={kind == @stream.kind}
          >
            {stream_kind(kind)}
          </option>
        </select>
      </label>
      <div class="w-44"><.input label="Name" name="name" value={@stream.name} /></div>
      <div class="w-32">
        <.input
          label="Amount a year"
          name="annual_amount"
          value={@stream.annual_amount && Decimal.to_string(Decimal.round(@stream.annual_amount, 2))}
        />
      </div>
      <div class="w-24">
        <.input label="From year" name="start_year" value={@stream.start_year} placeholder="Now" />
      </div>
      <div class="w-24">
        <.input label="To year" name="end_year" value={@stream.end_year} placeholder="End" />
      </div>
      <label class="flex items-center gap-1.5 py-1">
        <input type="checkbox" name="indexed" value="true" checked={@stream.indexed} />
        Rises with inflation
      </label>
      <label class="flex items-center gap-1.5 py-1">
        <input type="checkbox" name="uncertain" value="true" checked={@stream.uncertain} /> Uncertain
      </label>
      <button class="button-primary">Save</button>
      <button type="button" phx-click="cancel" class="button">Cancel</button>
      <button
        :if={@stream.id}
        type="button"
        phx-click="delete_stream"
        phx-value-id={@stream.id}
        data-confirm={"Delete #{@stream.name}?"}
        class="button-link py-1"
      >Delete</button>
      <.error_message message={@error} />
    </form>
    """
  end

  attr :label, :string, required: true
  attr :name, :string, required: true
  attr :value, :any, required: true
  attr :placeholder, :string, default: nil
  attr :class, :string, default: nil

  defp input(assigns) do
    ~H"""
    <label class={@class}>
      <span class="block text-muted">{@label}</span>
      <input name={@name} value={@value} placeholder={@placeholder} class="field w-full" />
    </label>
    """
  end
end
