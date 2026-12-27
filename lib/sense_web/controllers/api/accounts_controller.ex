defmodule SenseWeb.Api.AccountsController do
  use SenseWeb, :controller

  import SenseWeb.Api.Response

  alias Sense.{Accounts, BalanceHistory, DerivedId, Today}

  @default_balance_days 30

  def index(conn, params) do
    {accounts, pagination} = conn.assigns.user_id |> Accounts.list_open_accounts() |> page(params)
    json(conn, %{accounts: Enum.map(accounts, &account/1), pagination: pagination})
  end

  def show(conn, %{"id" => id}) do
    with_account(conn, id, &json(conn, account(&1)))
  end

  @doc "Newest first."
  def balances(conn, %{"account_id" => id} = params) do
    with_account(conn, id, fn account ->
      to = date(params["end_date"]) || Today.date(conn.assigns.user_id)
      from = date(params["start_date"]) || Date.add(to, 1 - @default_balance_days)

      {days, pagination} =
        account.id
        |> BalanceHistory.account_balance(from, to)
        |> Enum.reverse()
        |> page(params)

      balances =
        for day <- days do
          %{
            id: DerivedId.from([account.id, day.date]),
            date: day.date,
            currency: "USD",
            balance: money(day.value),
            balance_cents: cents(day.value),
            account: %{
              id: account.id,
              name: account.name,
              account_type: account_type(account.type)
            }
          }
        end

      json(conn, %{balances: balances, pagination: pagination})
    end)
  end

  # The Flutter app reads the list from the end and stops at the first older date.
  def holdings(conn, params) do
    accounts =
      for account <- Accounts.list_open_accounts(conn.assigns.user_id),
          params["account_id"] in [nil, account.id],
          do: account

    {holdings, pagination} =
      for(
        account <- accounts,
        holding <- Accounts.current_holdings([account.id]),
        do: holding(account, holding)
      )
      |> Enum.sort_by(& &1.date, Date)
      |> page(params)

    json(conn, %{holdings: holdings, pagination: pagination})
  end

  defp holding(account, holding) do
    %{
      id: DerivedId.from([account.id, holding.security_id, holding.date]),
      date: holding.date,
      qty: decimal(holding.quantity),
      price: money(holding.price),
      amount: money(holding.amount),
      avg_cost: holding.average_cost && money(holding.average_cost),
      currency: "USD",
      account: %{id: account.id, name: account.name, account_type: account_type(account.type)},
      security: %{id: holding.security_id, ticker: holding.ticker, name: holding.name}
    }
  end

  def trades(conn, params) do
    {trades, pagination} =
      conn.assigns.user_id
      |> Accounts.list_trades(params["account_id"], date(params["start_date"]))
      |> page(params)

    json(conn, %{trades: Enum.map(trades, &trade/1), pagination: pagination})
  end

  defp trade(trade) do
    %{
      id: trade.id,
      date: trade.date,
      name: trade.name,
      amount: money(trade.amount),
      currency: "USD",
      qty: decimal(trade.qty),
      price: money(trade.price),
      investment_activity_label: trade.investment_activity_label,
      account: account_summary(trade),
      security:
        trade.security_id &&
          %{id: trade.security_id, ticker: trade.ticker, name: trade.security_name}
    }
  end

  def balance_sheet(conn, _params) do
    accounts = Accounts.list_open_accounts(conn.assigns.user_id)
    {assets, liabilities} = Enum.split_with(accounts, &(&1.classification == "asset"))

    json(conn, %{
      currency: "USD",
      net_worth: accounts |> Accounts.net_worth() |> amount(),
      assets: assets |> total() |> amount(),
      liabilities: liabilities |> total() |> amount()
    })
  end

  defp with_account(conn, id, respond) do
    case Accounts.get_account(conn.assigns.user_id, id) do
      nil -> not_found(conn)
      account -> respond.(account)
    end
  end

  defp total(accounts),
    do: Enum.reduce(accounts, Decimal.new(0), &Decimal.add(&1.balance, &2))

  defp amount(amount), do: %{amount: decimal(amount), currency: "USD", formatted: money(amount)}

  defp account(account) do
    %{
      id: account.id,
      name: account.name,
      balance: money(account.balance),
      balance_cents: cents(account.balance),
      cash_balance: money(account.cash_balance),
      cash_balance_cents: cents(account.cash_balance),
      currency: "USD",
      classification: account.classification,
      account_type: account_type(account.type),
      subtype: account.subtype,
      status: account.status,
      institution_name: account.institution_name,
      exclude_from_reports: false,
      created_at: timestamp(account.created_at),
      updated_at: timestamp(account.updated_at)
    }
  end
end
