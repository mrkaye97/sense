defmodule Sense.Repo.Migrations.AddOwnersAndInvites do
  use Ecto.Migration

  @owned_tables ~w(accounts plaid_items categories rules budgets)

  def up do
    for table <- @owned_tables do
      execute("alter table #{table} add column user_id uuid references users")
      # Fails when there is more than one user, because then the owner isn't known.
      execute("update #{table} set user_id = (select id from users)")
      execute("alter table #{table} alter column user_id set not null")
    end

    execute(
      "alter table categories drop constraint categories_name_key, add unique (user_id, name)"
    )

    execute("alter table budgets drop constraint budgets_month_key, add unique (user_id, month)")

    execute("""
    create table invites (
      id uuid primary key default gen_random_uuid(),
      invited_by uuid not null references users,
      created_at timestamptz not null default now()
    )
    """)
  end
end
