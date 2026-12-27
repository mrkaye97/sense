defmodule SenseWeb.InvestmentsLive do
  use SenseWeb, :live_view

  import SenseWeb.LineChart

  alias Sense.{Accounts, Investments, Today}
  alias SenseWeb.Period

  @small_share Decimal.new("0.01")

  def handle_params(params, _uri, socket) do
    user_id = socket.assigns.user_id
    today = Today.date(user_id)
    period = Period.key(Map.put_new(params, "period", "ytd"))
    accounts = user_id |> Accounts.list_open_accounts() |> Enum.filter(&(&1.type == "Investment"))

    daily_values =
      Investments.daily_values(user_id, Period.first_date(period, user_id, today), today)

    account_ids = Enum.map(accounts, & &1.id)
    holdings = Accounts.current_holdings(account_ids)

    {:noreply,
     socket
     |> assign(
       page_title: "Investments",
       period: period,
       total: total(accounts, & &1.balance),
       today: today,
       maturing: Accounts.list_maturing_holdings(account_ids),
       days: Investments.total_daily_values(daily_values),
       accounts:
         for(
           account <- Enum.sort_by(accounts, & &1.balance, {:desc, Decimal}),
           do: Map.put(account, :growth, Investments.growth(daily_values[account.id]))
         )
     )
     |> assign_holdings(holdings)}
  end

  defp assign_holdings(socket, holdings) do
    %{total: total, accounts: accounts} = socket.assigns
    in_cash = Decimal.sub(total, total(holdings, & &1.amount))
    combined = Investments.combine_holdings(holdings)
    with_cost = Enum.filter(combined, & &1.cost)

    {small, large} =
      Enum.split_with(combined, &Decimal.lt?(&1.value, Decimal.mult(total, @small_share)))

    assign(socket,
      large_holdings: large,
      small_holdings: small,
      in_cash: if(accounts != [], do: in_cash, else: Decimal.new(0)),
      cost: total(with_cost, & &1.cost),
      gain: total(with_cost, & &1.gain)
    )
  end

  def render(assigns) do
    assigns =
      assign(assigns, growth: if(assigns.days != [], do: Investments.growth(assigns.days)))

    ~H"""
    <Layouts.app current_page={:investments}>
      <.page_header title="Investments">
        <:actions>
          <.period_links
            :if={@accounts != []}
            selected={@period}
            path_for={&~p"/investments?#{%{period: &1}}"}
          />
        </:actions>
      </.page_header>
      <p :if={@accounts == []} class="text-muted">No investment accounts yet.</p>

      <div :if={@accounts != []} class="space-y-9">
        <section>
          <dl id="growth" class="mb-5 grid gap-x-6 gap-y-4 *:min-h-18 sm:grid-cols-2 lg:grid-cols-4">
            <.figure label="Value" value={money(@total)}>
              {signed_money(Decimal.add(@growth.added, @growth.growth))} since {short_date(
                hd(@days).date
              )}
            </.figure>
            <.figure
              label="Growth"
              value={signed_money(@growth.growth)}
              class={sign_class(@growth.growth)}
            >
              <span :if={@growth.rate}>{percent(@growth.rate, Decimal.new(1))} of the average amount invested</span>
            </.figure>
            <.figure label="Money added" value={signed_money(@growth.added)}>
              minus what was taken out
            </.figure>
            <.figure
              label="Gain on what you hold"
              value={signed_money(@gain)}
              class={sign_class(@gain)}
            >
              {percent(Decimal.abs(@gain), @cost)} {if Decimal.negative?(@gain),
                do: "below",
                else: "above"} the {money(@cost, decimals: 0)} it cost
            </.figure>
          </dl>
          <ul class="flex flex-wrap justify-end gap-x-4 text-xs text-muted" aria-hidden="true">
            <li class="flex items-center gap-1.5">
              <span class="w-4 border-t-2 border-investments"></span>Value
            </li>
            <li class="flex items-center gap-1.5">
              <span class="w-4 border-t-2 border-faint"></span>Without growth
            </li>
          </ul>
          <.line_chart
            id="investments-chart"
            label="Value of your investments, and what it would be without growth"
            class="h-60"
            lines={[
              %{points: Enum.map(@days, &point(&1.date, &1.value)), class: "text-investments"},
              %{
                points: Enum.map(@days, &point(&1.date, Decimal.add(@growth.started_with, &1.added))),
                class: "text-faint"
              }
            ]}
          />
          <p class="mt-1 text-xs text-muted">
            Dividends and interest are growth. Money added that isn't in your transactions counts as growth too.
          </p>
        </section>

        <.section title="Accounts">
          <table class="w-full">
            <thead>
              <tr class="text-muted">
                <th class="pb-1 text-left font-normal">Account</th>
                <th class="hidden pb-1 text-right font-normal sm:table-cell">Money added</th>
                <th class="pb-1 text-right font-normal">Growth</th>
                <th class="hidden pb-1 text-right font-normal sm:table-cell">Rate</th>
                <th class="pb-1 text-right font-normal">Value</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={account <- @accounts} class="clickable-row">
                <td class="py-1.5 pr-3">
                  <.link navigate={~p"/accounts/#{account.id}"} class="row-link">{account.name}</.link>
                </td>
                <td class="hidden text-right sm:table-cell">{signed_money(account.growth.added)}</td>
                <td class="text-right">{signed_money(account.growth.growth)}</td>
                <td class="hidden text-right text-muted sm:table-cell">
                  {if account.growth.rate, do: percent(account.growth.rate, Decimal.new(1)), else: "–"}
                </td>
                <td class="pl-3 text-right">{money(account.balance)}</td>
              </tr>
            </tbody>
          </table>
        </.section>

        <.section :if={@maturing != []} title="Maturing">
          <table id="maturing" class="w-full">
            <thead>
              <tr class="text-muted">
                <th class="pb-1 text-left font-normal">Security</th>
                <th class="pb-1 pl-3 text-right font-normal">Date</th>
                <th class="hidden pb-1 pl-3 text-right font-normal sm:table-cell">In</th>
                <th class="pb-1 pl-3 text-right font-normal">Value now</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={holding <- @maturing}>
                <td class="py-1.5">
                  {holding.ticker} <span class="text-muted">{holding.name}</span>
                </td>
                <td class="pl-3 text-right whitespace-nowrap">{short_date(holding.maturity_date)}</td>
                <td class="hidden pl-3 text-right whitespace-nowrap text-muted sm:table-cell">
                  {time_until(holding.maturity_date, @today)}
                </td>
                <td class="pl-3 text-right">{money(holding.amount)}</td>
              </tr>
            </tbody>
          </table>
        </.section>

        <.section title="Holdings in all accounts">
          <table id="holdings" class="w-full table-fixed">
            <thead>
              <tr class="text-muted">
                <th class="pb-1 text-left font-normal">Security</th>
                <th class="hidden w-1/6 lg:table-cell"><span class="sr-only">Share</span></th>
                <th class="pb-1 text-right font-normal w-16 sm:w-20">Share</th>
                <th class="hidden w-32 pb-1 text-right font-normal md:table-cell">Cost</th>
                <th class="hidden pb-1 text-right font-normal sm:table-cell sm:w-44">Gain</th>
                <th class="pb-1 text-right font-normal w-28 sm:w-32">Value</th>
              </tr>
            </thead>
            <tbody>
              <.holding_row :for={holding <- @large_holdings} holding={holding} total={@total} />
              <.holding_row
                :if={not Decimal.equal?(@in_cash, 0)}
                holding={%{ticker: "Cash", name: nil, value: @in_cash, cost: nil, gain: nil}}
                total={@total}
              />
            </tbody>
          </table>
          <details :if={@small_holdings != []} class="mt-3">
            <summary class="button-link">
              {length(@small_holdings)} holdings under 1% each, {money(
                total(@small_holdings, & &1.value)
              )} together
            </summary>
            <table class="mt-1 w-full table-fixed">
              <tbody>
                <.holding_row :for={holding <- @small_holdings} holding={holding} total={@total} />
              </tbody>
            </table>
          </details>
        </.section>
      </div>
    </Layouts.app>
    """
  end

  attr :holding, :map, required: true
  attr :total, Decimal, required: true

  defp holding_row(assigns) do
    ~H"""
    <tr>
      <td class="truncate py-1.5 pr-3" title={@holding.name || @holding.ticker}>
        <span>{@holding.ticker}</span>
        <span class="ml-1 hidden text-muted sm:inline">{@holding.name}</span>
      </td>
      <td class="hidden w-1/6 pr-3 lg:table-cell">
        <div
          class="h-1.5 rounded-full bg-investments"
          style={"width: #{@holding.value |> percent_of(@total) |> Decimal.max(0)}%"}
        >
        </div>
      </td>
      <td class="w-16 text-right text-muted sm:w-20">{percent(@holding.value, @total)}</td>
      <td class="hidden w-32 text-right text-muted md:table-cell">
        {if @holding.cost, do: money(@holding.cost), else: "–"}
      </td>
      <td class="hidden text-right sm:table-cell sm:w-44">
        <span :if={@holding.gain}>{signed_money(@holding.gain)}</span>
        <span :if={@holding.gain} class="ml-1 text-muted">{percent(@holding.gain, @holding.cost)}</span>
        <span :if={!@holding.gain}>–</span>
      </td>
      <td class="w-28 pl-3 text-right sm:w-32">{money(@holding.value)}</td>
    </tr>
    """
  end

  defp time_until(date, today) do
    case Date.diff(date, today) do
      days when days <= 0 -> "now"
      1 -> "1 day"
      days when days < 100 -> "#{days} days"
      days when days < 730 -> "#{round(days / 30.4)} months"
      days -> "#{round(days / 365.25)} years"
    end
  end

  defp point(date, value), do: %{label: short_date(date), value: value, text: money(value)}

  defp sign_class(amount), do: if(Decimal.negative?(amount), do: "text-negative")

  defp total(rows, amount), do: Enum.reduce(rows, Decimal.new(0), &Decimal.add(amount.(&1), &2))
end
