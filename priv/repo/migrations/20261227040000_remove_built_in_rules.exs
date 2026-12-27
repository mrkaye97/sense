defmodule Sense.Repo.Migrations.RemoveBuiltInRules do
  use Ecto.Migration

  # `Sense.Rules.run/2` now always does these after the rules.
  def up do
    execute("delete from rules where fill_similar_merchants or classify_category")

    execute("""
    alter table rules
      drop constraint rules_change_something,
      drop column fill_similar_merchants,
      drop column classify_category,
      add constraint rules_change_something check (
        exclude or spread_over_year
        or num_nonnulls(set_category_id, set_name, set_investment_activity_label) > 0
      )
    """)
  end

  def down do
    execute("""
    alter table rules
      drop constraint rules_change_something,
      add column fill_similar_merchants boolean not null default false,
      add column classify_category boolean not null default false,
      add constraint rules_change_something check (
        exclude or spread_over_year or fill_similar_merchants or classify_category
        or num_nonnulls(set_category_id, set_name, set_investment_activity_label) > 0
      )
    """)

    execute("""
    insert into rules (user_id, active, position, fill_similar_merchants, classify_category)
    select users.id, true, last.position + built_in.place, built_in.place = 1, built_in.place = 2
    from users
    cross join (values (1), (2)) as built_in (place)
    cross join (select coalesce(max(position), 0) as position from rules) last
    """)
  end
end
