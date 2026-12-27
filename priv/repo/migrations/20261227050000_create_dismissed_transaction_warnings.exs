defmodule Sense.Repo.Migrations.CreateDismissedTransactionWarnings do
  use Ecto.Migration

  def up do
    execute("""
    create table dismissed_transaction_warnings (
      transaction_id uuid not null references transactions (id) on delete cascade,
      kind text not null,
      primary key (transaction_id, kind)
    )
    """)
  end

  def down, do: execute("drop table dismissed_transaction_warnings")
end
