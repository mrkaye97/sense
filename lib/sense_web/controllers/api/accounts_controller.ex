defmodule SenseWeb.Api.AccountsController do
  use SenseWeb, :controller

  import SenseWeb.Api.Response

  alias Sense.{Accounts, BalanceHistory, Today}

  @default_balance_count 30
  @maximum_balance_count 100

  def index(conn, _params) do
    accounts = conn.assigns.user_id |> Accounts.list_open_accounts() |> Enum.map(&account/1)
    json(conn, %{accounts: accounts, pagination: single_page(accounts)})
  end

  def show(conn, %{"id" => id}) do
    with_account(conn, id, &json(conn, account(&1)))
  end

  @doc "One balance for each of the latest days, newest first."
  def balances(conn, %{"account_id" => id} = params) do
    with_account(conn, id, fn account ->
      count =
        case Integer.parse(params["per_page"] || "") do
          {count, ""} when count in 1..@maximum_balance_count -> count
          _ -> @default_balance_count
        end

      today = Today.date(conn.assigns.user_id)

      balances =
        account.id
        |> BalanceHistory.account_balance(Date.add(today, 1 - count), today)
        |> Enum.reverse()
        |> Enum.map(
          &%{
            id: &1.date,
            date: &1.date,
            currency: "USD",
            balance: money(&1.value),
            balance_cents: cents(&1.value)
          }
        )

      json(conn, %{balances: balances, pagination: single_page(balances)})
    end)
  end

  # The app reads the list from the end and stops at the first older date.
  def holdings(conn, %{"account_id" => id}) do
    with_account(conn, id, fn account ->
      holdings =
        account.id
        |> Accounts.current_holdings()
        |> Enum.sort_by(& &1.date, Date)
        |> Enum.map(
          &%{
            id: &1.ticker,
            date: &1.date,
            qty: &1.qty,
            price: money(&1.price),
            amount: money(&1.amount),
            currency: "USD",
            security: %{ticker: &1.ticker, name: &1.name}
          }
        )

      json(conn, %{holdings: holdings, pagination: single_page(holdings)})
    end)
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

  defp amount(amount), do: %{amount: amount, currency: "USD", formatted: money(amount)}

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
      account_type: Macro.underscore(account.type),
      subtype: account.subtype,
      status: account.status,
      institution_name: account.institution_name
    }
  end
end
