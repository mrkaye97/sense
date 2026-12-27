defmodule Sense.Repo.Migrations.RecalculateAccountsWithMaturedDeposits do
  use Ecto.Migration

  # A certificate of deposit was missing from the balances before it matured.
  def up do
    execute("""
    update accounts a
    set history_valid_until = null
    where exists (
      select 1 from transactions t
      where t.account_id = a.id and t.name ilike '%redemption payout%'
    )
    """)
  end

  def down, do: :ok
end
