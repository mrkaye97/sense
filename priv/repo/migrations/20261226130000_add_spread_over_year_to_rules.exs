defmodule Sense.Repo.Migrations.AddSpreadOverYearToRules do
  use Ecto.Migration

  def up do
    execute("""
    alter table rules
      add column spread_over_year boolean not null default false,
      drop constraint rules_change_something,
      add constraint rules_change_something check (
        exclude or spread_over_year or fill_similar_merchants or classify_category
        or num_nonnulls(set_category_id, set_name, set_investment_activity_label) > 0
      )
    """)
  end

  def down do
    execute("""
    alter table rules
      drop constraint rules_change_something,
      drop column spread_over_year,
      add constraint rules_change_something check (
        exclude or fill_similar_merchants or classify_category
        or num_nonnulls(set_category_id, set_name, set_investment_activity_label) > 0
      )
    """)
  end
end
