defmodule Sense.Repo.Migrations.RecalculateAccountsWithSplitTransactions do
  use Ecto.Migration

  # Their balances began at the earliest split part instead of the first transaction.
  def up do
    execute("""
    update accounts a
    set history_valid_until = null
    where exists (
      select 1 from transactions t where t.account_id = a.id and t.split_from_id is not null
    )
    """)
  end

  def down, do: :ok
end
