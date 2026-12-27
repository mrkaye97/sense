defmodule Sense.Repo.Migrations.CreatePlaidKeys do
  use Ecto.Migration

  def up do
    execute("""
    create table plaid_keys (
      user_id uuid primary key references users on delete cascade,
      encrypted_client_id text not null,
      encrypted_secret text not null
    )
    """)
  end

  def down, do: execute("drop table plaid_keys")
end
