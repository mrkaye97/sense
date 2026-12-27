defmodule Sense.Repo.Migrations.CreateYearlyBudgets do
  use Ecto.Migration

  def up do
    execute("""
    create table yearly_budgets (
      category_id uuid not null,
      user_id uuid not null,
      year integer not null,
      amount numeric not null check (amount >= 0),
      primary key (category_id, year),
      foreign key (category_id, user_id) references categories (id, user_id)
    )
    """)
  end

  def down, do: execute("drop table yearly_budgets")
end
