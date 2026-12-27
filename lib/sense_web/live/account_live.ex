defmodule SenseWeb.AccountLive do
  use SenseWeb, :live_view

  import SenseWeb.LineChart

  alias Sense.{Accounts, BalanceHistory, CardCredits, Categories, Today}
  alias SenseWeb.{ManualAccountModal, PageNumber, Period, TransactionModal}

  @page_size 100
  @membership_years 3

  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       categories: Categories.list(socket.assigns.user_id),
       editing_id: nil,
       editing_account: false
     )}
  end

  def handle_params(%{"id" => id} = params, _uri, socket) do
    {:noreply,
     socket
     |> assign(period: Period.key(params), page: PageNumber.from_params(params))
     |> load_account(id)}
  end

  def handle_event("edit_transaction", %{"id" => id}, socket) do
    {:noreply, assign(socket, editing_id: id)}
  end

  def handle_event("edit_account", _params, socket) do
    {:noreply, assign(socket, editing_account: true)}
  end

  def handle_info({ManualAccountModal, :closed}, socket) do
    {:noreply, assign(socket, editing_account: false)}
  end

  def handle_info({ManualAccountModal, {:saved, id}}, socket) do
    {:noreply, socket |> assign(editing_account: false) |> load_account(id)}
  end

  def handle_info({TransactionModal, {:edit, id}}, socket) do
    {:noreply, assign(socket, editing_id: id)}
  end

  def handle_info({TransactionModal, :saved}, socket) do
    {:noreply, load_account(socket, socket.assigns.account.id)}
  end

  defp load_account(socket, id) do
    user_id = socket.assigns.user_id

    case Accounts.get_account(user_id, id) do
      nil ->
        push_navigate(socket, to: ~p"/")

      account ->
        %{period: period, page: page} = socket.assigns
        today = Today.date(user_id)
        entries = Accounts.list_entries(id, @page_size + 1, (page - 1) * @page_size)

        assign(socket,
          page_title: account.name,
          account: account,
          history:
            BalanceHistory.account_balance(id, Period.first_date(period, user_id, today), today),
          holdings: Accounts.current_holdings([id]),
          card_credits:
            if(account.type == "CreditCard",
              do: CardCredits.by_membership_year(id, @membership_years)
            ),
          entries: Enum.take(entries, @page_size),
          has_next_page: length(entries) > @page_size
        )
    end
  end

  def render(assigns) do
    ~H"""
    <Layouts.app current_page={:accounts}>
      <.page_header title={@account.name}>
        <span :if={@account.institution_name} class="text-muted">{@account.institution_name}</span>
        <:actions :if={@account.bank_id == nil and @account.status == "active"}>
          <button type="button" phx-click="edit_account" class="button">Edit</button>
        </:actions>
      </.page_header>
      <div class="flex flex-wrap items-end justify-between gap-x-6 gap-y-2">
        <dl>
          <dt class="text-muted">
            {if @account.classification == "liability", do: "Owed", else: "Balance"}
          </dt>
          <dd class="text-2xl">
            {money(@account.balance)}
          </dd>
          <dd :if={@account.type == "Investment" and @account.bank_id != nil} class="mt-1 text-muted">
            {money(@account.cash_balance)} in cash
          </dd>
          <dd :if={@account.paycheck_contribution} class="mt-1 text-muted">
            {money(@account.paycheck_contribution)} added from each paycheck
          </dd>
        </dl>
        <.period_links selected={@period} path_for={&~p"/accounts/#{@account.id}?#{%{period: &1}}"} />
      </div>
      <.line_chart
        id="balance-chart"
        label={"Balance of #{@account.name} over time"}
        class="mt-5 h-60"
        lines={[
          %{
            points:
              Enum.map(
                @history,
                &%{label: short_date(&1.date), value: &1.value, text: money(&1.value)}
              ),
            class: "text-accent"
          }
        ]}
      />

      <.section :if={@holdings != []} title="Holdings" class="mt-9">
        <:actions><span class="text-muted">as of {short_date(hd(@holdings).date)}</span></:actions>
        <table class="w-full">
          <thead>
            <tr class="text-muted">
              <th class="text-left pb-1 font-normal">Security</th>
              <th class="hidden text-right pb-1 font-normal sm:table-cell">Quantity</th>
              <th class="hidden text-right pb-1 font-normal sm:table-cell">Price</th>
              <th class="hidden text-right pb-1 font-normal sm:table-cell">Average cost</th>
              <th class="text-right pb-1 font-normal">Value</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={holding <- @holdings}>
              <td class="py-1.5 pr-3">
                <span>{holding.ticker}</span>
                <span class="ml-1 text-muted">{holding.name}</span>
              </td>
              <td class="hidden py-1.5 text-right sm:table-cell">{quantity(holding.quantity)}</td>
              <td class="hidden py-1.5 text-right sm:table-cell">{money(holding.price)}</td>
              <td class="hidden py-1.5 text-right sm:table-cell">
                {if holding.average_cost, do: money(holding.average_cost), else: "–"}
              </td>
              <td class="py-1.5 text-right">{money(holding.amount)}</td>
            </tr>
          </tbody>
        </table>
      </.section>

      <.credits_and_annual_fee
        :if={@card_credits && @card_credits.years != []}
        card_credits={@card_credits}
      />

      <.section title="Activity" class="mt-9">
        <.entries_table entries={@entries} />
        <.page_links
          page={@page}
          has_next_page={@has_next_page}
          path_for={&~p"/accounts/#{@account.id}?#{%{period: @period, page: &1}}"}
        />
      </.section>
      <.live_component
        :if={@editing_id}
        module={TransactionModal}
        id="transaction-modal"
        user_id={@user_id}
        transaction_id={@editing_id}
        categories={@categories}
      />
      <.live_component
        :if={@editing_account}
        module={ManualAccountModal}
        id="manual-account-modal"
        user_id={@user_id}
        account={@account}
      />
    </Layouts.app>
    """
  end

  attr :card_credits, :map, required: true

  defp credits_and_annual_fee(assigns) do
    ~H"""
    <.section title="Credits and annual fee" class="mt-9">
      <div class="overflow-x-auto">
        <table id="card-credits" class="w-full">
          <thead>
            <tr class="text-muted">
              <th class="pb-1 text-left font-normal">Credit</th>
              <th
                :for={year <- @card_credits.years}
                class="pb-1 pl-4 text-right align-bottom font-normal sm:whitespace-nowrap"
              >
                {membership_year_label(year)}
              </th>
            </tr>
          </thead>
          <tbody>
            <tr :for={credit <- @card_credits.credits}>
              <td class="py-1.5">{credit.name}</td>
              <td :for={amount <- credit.amounts} class="py-1.5 pl-4 text-right">
                {if Decimal.positive?(amount), do: money(amount), else: "–"}
              </td>
            </tr>
          </tbody>
          <tfoot>
            <tr class="border-t border-line">
              <td class="py-1.5">All credits</td>
              <td :for={total <- @card_credits.totals} class="py-1.5 pl-4 text-right">
                {money(total)}
              </td>
            </tr>
            <tr>
              <td class="py-1.5">Annual fee</td>
              <td :for={year <- @card_credits.years} class="py-1.5 pl-4 text-right">
                {signed_money(Decimal.negate(year.fee))}
              </td>
            </tr>
            <tr>
              <td class="py-1.5">Credits minus fee</td>
              <td
                :for={{year, total} <- Enum.zip(@card_credits.years, @card_credits.totals)}
                class="py-1.5 pl-4 text-right"
              >
                {total |> Decimal.sub(year.fee) |> signed_money()}
              </td>
            </tr>
          </tfoot>
        </table>
      </div>
      <p class="mt-3 text-xs text-muted">
        Counts money back whose name says credit, reimbursement or reward. Rename a transaction to add it or leave it out.
      </p>
    </.section>
    """
  end

  defp membership_year_label(%{next_fee_date: nil, from: from}),
    do: "Since #{Calendar.strftime(from, "%b %Y")}"

  defp membership_year_label(%{next_fee_date: next_fee_date, from: from}),
    do: "#{Calendar.strftime(from, "%b %Y")} – #{Calendar.strftime(next_fee_date, "%b %Y")}"
end
