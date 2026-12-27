defmodule Sense.Repo.Migrations.AddMaturityDatesAndWeeklyEmail do
  use Ecto.Migration

  def change do
    alter table(:securities) do
      add :maturity_date, :date
    end

    alter table(:users) do
      add :weekly_email, :boolean, null: false, default: false
    end
  end
end
