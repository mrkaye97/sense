defmodule Sense.Repo.Migrations.DropTypedLivingCosts do
  use Ecto.Migration

  # Living costs now come from the last twelve months of transactions.
  def up do
    execute("delete from retirement_plan_streams where source = 'seeded_living_costs'")
    execute("alter table retirement_plan_streams drop column source")
    execute("drop type retirement_stream_source")
  end

  def down do
    execute("create type retirement_stream_source as enum ('manual', 'seeded_living_costs')")

    execute("""
    alter table retirement_plan_streams
      add column source retirement_stream_source not null default 'manual'
    """)
  end
end
