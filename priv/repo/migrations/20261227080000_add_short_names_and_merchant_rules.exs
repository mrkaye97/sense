defmodule Sense.Repo.Migrations.AddShortNamesAndMerchantRules do
  use Ecto.Migration

  # Transactions from a bank are named "Merchant - TEXT FROM THE BANK", but older ones
  # don't have the merchant on its own. A prefix in capitals is the bank's text too.
  def up do
    execute("""
    alter table rules
      add column set_merchant_name text,
      drop constraint rules_change_something,
      add constraint rules_change_something check (
        exclude or spread_over_year
        or num_nonnulls(
          set_category_id, set_name, set_merchant_name, set_investment_activity_label
        ) > 0
      )
    """)

    # What's shown in lists. A part of a yearly charge keeps its " (3 of 12)".
    execute("""
    alter table transactions add column short_name text not null generated always as (
      case
        when 'name' = any(edited_fields) or name_set_by is not distinct from 'rule' then name
        when merchant_name_set_by = 'rule' and split_from_id is null then merchant_name
        when starts_with(name, merchant_name || ' - ')
          then merchant_name || coalesce(substring(name from ' \\(\\d+ of 12\\)$'), '')
        else name
      end
    ) stored
    """)

    execute("""
    update transactions t
    set merchant_name = split_part(t.name, ' - ', 1), merchant_name_set_by = 'plaid'
    from accounts a
    where a.id = t.account_id
      and a.type <> 'Investment'
      and t.external_id is not null
      and t.merchant_name is null
      and 'merchant_name' <> all(t.edited_fields)
      and t.kind not in ('funds_movement', 'cc_payment')
      and t.name like '% - %'
      and split_part(t.name, ' - ', 1) <> upper(split_part(t.name, ' - ', 1))
    """)

    execute("""
    update transactions part
    set merchant_name = original.merchant_name, merchant_name_set_by = 'plaid'
    from transactions original
    where original.id = part.split_from_id
      and part.merchant_name is null
      and original.merchant_name is not null
    """)

    # The next sync looks for the merchants of the others among these.
    execute("update transactions set rules_checked_at = null where merchant_name is null")
  end

  def down do
    execute("alter table transactions drop column short_name")
    execute("delete from rules where set_merchant_name is not null")

    execute("""
    alter table rules
      drop constraint rules_change_something,
      drop column set_merchant_name,
      add constraint rules_change_something check (
        exclude or spread_over_year
        or num_nonnulls(set_category_id, set_name, set_investment_activity_label) > 0
      )
    """)
  end
end
