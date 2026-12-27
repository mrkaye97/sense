defmodule Sense.Repo.Migrations.AddUncertainToRetirementPlanStreams do
  use Ecto.Migration

  def change do
    alter table(:retirement_plan_streams) do
      add :uncertain, :boolean, null: false, default: false
    end
  end
end
