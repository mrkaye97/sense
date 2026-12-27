defmodule Sense.WeeklySummary do
  @moduledoc "What the weekly email tells a person about their money and their banks."

  alias Sense.{Accounts, Banks, Repo, SignIn, Spending, Today, TransactionWarnings}

  @days_until_maturity 30
  @days_without_sync 2

  def enabled?(user_id) do
    [%{weekly_email: enabled}] =
      Repo.rows!("select weekly_email from users where id = $1", [user_id])

    enabled
  end

  def set_enabled(user_id, enabled) do
    Repo.query!("update users set weekly_email = $2, updated_at = now() where id = $1", [
      user_id,
      enabled
    ])
  end

  def list_user_ids_with_email,
    do: for(id <- SignIn.list_user_ids(), enabled?(id), do: id)

  @doc "The spending is of the seven days before today, and of the seven before those."
  def get(user_id) do
    today = Today.date(user_id)
    to_review = Spending.list_transactions_to_review(user_id)

    %{
      from: Date.add(today, -7),
      to: Date.add(today, -1),
      spent: spent(user_id, Date.add(today, -7), Date.add(today, -1)),
      previously_spent: spent(user_id, Date.add(today, -14), Date.add(today, -8)),
      warnings: TransactionWarnings.list(user_id, today),
      without_category_count: Enum.count(to_review, &(&1.category_id == nil)),
      to_confirm_count: Enum.count(to_review, &(&1.category_id != nil)),
      banks_not_syncing: Enum.reject(Banks.list(user_id), &syncing?/1),
      maturing: maturing_soon(user_id, today)
    }
  end

  defp spent(user_id, from, to),
    do: user_id |> Spending.cumulative_daily_spending(from, to) |> List.last() |> Map.get(:total)

  defp syncing?(bank) do
    bank.status != "requires_update" and
      DateTime.diff(DateTime.utc_now(), bank.updated_at, :day) < @days_without_sync
  end

  defp maturing_soon(user_id, today) do
    user_id
    |> Accounts.list_open_accounts()
    |> Enum.map(& &1.id)
    |> Accounts.list_maturing_holdings()
    |> Enum.filter(&(Date.diff(&1.maturity_date, today) in 0..@days_until_maturity))
  end
end
