defmodule Sense.Repo.Migrations.AddPaycheckContributionsToAccounts do
  use Ecto.Migration

  def up do
    execute("""
    alter table accounts
      add column paycheck_contribution numeric check (paycheck_contribution > 0),
      add column contributions_added_until date,
      add constraint accounts_paycheck_contribution_complete check (
        num_nonnulls(paycheck_contribution, contributions_added_until) in (0, 2)
        and (paycheck_contribution is null or plaid_id is null)
      )
    """)
  end

  def down do
    execute("""
    alter table accounts
      drop constraint accounts_paycheck_contribution_complete,
      drop column paycheck_contribution,
      drop column contributions_added_until
    """)
  end
end
