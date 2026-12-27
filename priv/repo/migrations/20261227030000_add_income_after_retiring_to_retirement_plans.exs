defmodule Sense.Repo.Migrations.AddIncomeAfterRetiringToRetirementPlans do
  use Ecto.Migration

  def change do
    alter table(:retirement_plans) do
      add :income_after_retiring, :numeric
      add :income_after_retiring_until, :integer
    end
  end
end
