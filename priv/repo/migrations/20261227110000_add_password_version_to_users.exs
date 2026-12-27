defmodule Sense.Repo.Migrations.AddPasswordVersionToUsers do
  use Ecto.Migration

  def change do
    alter table(:users) do
      add :password_version, :integer, null: false, default: 0
    end
  end
end
