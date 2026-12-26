defmodule Sense.Repo.Migrations.EnforceRulesInTheDatabase do
  use Ecto.Migration

  def up do
    add_owners_to_foreign_keys()
    limit_categories_to_two_levels()
    move_rule_actions_to_columns()
    tighten_transactions()
    tighten_accounts_and_valuations()
    tighten_securities()
    execute("alter table users add check (email = lower(email))")
    replace_holdings()
    drop_unread_timestamps()
    unlink_changed_transfers()
    check_split_totals()
    lower_history_valid_until_after_changes()
  end

  defp add_owners_to_foreign_keys do
    for table <- ~w(accounts plaid_items categories budgets) do
      execute("alter table #{table} add unique (id, user_id)")
    end

    execute("""
    alter table accounts
      drop constraint accounts_plaid_item_id_fkey,
      add foreign key (plaid_item_id, user_id) references plaid_items (id, user_id)
    """)

    execute("alter table transactions add column user_id uuid")

    execute("""
    update transactions t set user_id = a.user_id from accounts a where a.id = t.account_id
    """)

    execute("""
    alter table transactions
      alter column user_id set not null,
      drop constraint transactions_account_id_fkey,
      drop constraint transactions_category_id_fkey,
      add foreign key (account_id, user_id) references accounts (id, user_id) on delete cascade,
      add foreign key (category_id, user_id) references categories (id, user_id)
        on delete set null (category_id)
    """)

    execute("alter table budget_categories add column user_id uuid")

    execute("""
    update budget_categories bc set user_id = b.user_id from budgets b where b.id = bc.budget_id
    """)

    execute("""
    alter table budget_categories
      alter column user_id set not null,
      drop constraint budget_categories_budget_id_fkey,
      drop constraint budget_categories_category_id_fkey,
      add foreign key (budget_id, user_id) references budgets (id, user_id) on delete cascade,
      add foreign key (category_id, user_id) references categories (id, user_id)
    """)
  end

  # `parent_is_top_level` is always true or null, so the foreign key only finds
  # parents that have no parent. It also stops a parent from getting one. The
  # second foreign key copies a parent's new colour to its subcategories.
  defp limit_categories_to_two_levels do
    execute("""
    alter table categories
      add column is_top_level boolean not null generated always as (parent_id is null) stored,
      add column parent_is_top_level boolean
        generated always as (case when parent_id is not null then true end) stored
    """)

    execute("""
    alter table categories
      add unique (id, user_id, is_top_level),
      add unique (id, color),
      drop constraint categories_parent_id_fkey,
      add foreign key (parent_id, user_id, parent_is_top_level)
        references categories (id, user_id, is_top_level),
      add foreign key (parent_id, color) references categories (id, color) on update cascade,
      add check (color ~ '^#[0-9a-fA-F]{6}$')
    """)
  end

  defp move_rule_actions_to_columns do
    # A null category erased the category of every transaction that matched.
    execute("""
    update rules set actions = actions - 'set_transaction_category', updated_at = now()
    where actions ? 'set_transaction_category'
      and actions ->> 'set_transaction_category' is null
    """)

    execute("delete from rules where actions = '{}'")

    execute("""
    update transactions set category_set_by = null
    where category_set_by = 'rule' and category_id is null
    """)

    execute("""
    alter table rules
      add column set_category_id uuid,
      add column set_name text,
      add column set_investment_activity_label investment_activity,
      add column exclude boolean not null default false,
      add column fill_similar_merchants boolean not null default false,
      add column classify_category boolean not null default false
    """)

    execute("""
    update rules
    set set_category_id = (actions ->> 'set_transaction_category')::uuid,
        set_name = actions ->> 'set_transaction_name',
        set_investment_activity_label =
          (actions ->> 'set_investment_activity_label')::investment_activity,
        exclude = actions ? 'exclude_transaction',
        fill_similar_merchants = actions ? 'fill_similar_merchants',
        classify_category = actions ? 'bayes_categorize'
    """)

    execute("""
    alter table rules
      drop column actions,
      add foreign key (set_category_id, user_id) references categories (id, user_id),
      add constraint rules_change_something check (
        exclude or fill_similar_merchants or classify_category
        or num_nonnulls(set_category_id, set_name, set_investment_activity_label) > 0
      )
    """)
  end

  defp tighten_transactions do
    execute("create type transaction_flow as enum ('income', 'expense', 'transfer')")

    execute("""
    create type transaction_field as enum (
      'name', 'date', 'amount', 'notes', 'excluded', 'kind', 'category_id', 'merchant_name',
      'investment_activity_label'
    )
    """)

    execute("alter table transactions alter column edited_fields drop default")

    execute("""
    alter table transactions
      alter column edited_fields type transaction_field[]
        using edited_fields::transaction_field[],
      alter column edited_fields set default '{}',
      add column flow transaction_flow not null generated always as (
        case
          when kind in ('funds_movement', 'cc_payment', 'investment_contribution')
            or coalesce(
              investment_activity_label in ('Transfer', 'Sweep In', 'Sweep Out', 'Exchange'), false
            )
            then 'transfer'::transaction_flow
          when amount < 0 then 'income'::transaction_flow
          else 'expense'::transaction_flow
        end
      ) stored
    """)
  end

  defp tighten_accounts_and_valuations do
    execute("""
    update accounts
    set disabled_at = case when status = 'disabled' then coalesce(disabled_at, updated_at) end
    """)

    execute("alter table accounts drop column status")
    execute("drop type account_status")

    for kind <- ~w(opening_anchor current_anchor) do
      execute("""
      create unique index valuations_one_#{kind}_idx on valuations (account_id)
      where kind = '#{kind}'
      """)
    end
  end

  defp tighten_securities do
    merge_securities_with_the_same_ticker()

    execute("update securities set failed_fetch_at = null where not offline")
    execute("drop index securities_ticker_exchange_idx")

    execute("""
    alter table securities
      drop column offline,
      drop column exchange_operating_mic
    """)

    execute("create unique index securities_ticker_idx on securities (upper(ticker))")
  end

  # Banks reported the same position under both, so the quantities aren't added up.
  defp merge_securities_with_the_same_ticker do
    execute("""
    create temporary table duplicates on commit drop as
    select id, kept_id
    from (
      select s.id,
             first_value(s.id) over (
               partition by upper(s.ticker)
               order by (select count(*) from trades where security_id = s.id) desc,
                        (select count(*) from holdings where security_id = s.id) desc,
                        s.created_at, s.id
             ) as kept_id
      from securities s
    ) ranked
    where id <> kept_id
    """)

    execute("""
    delete from holdings h
    using duplicates d
    where h.security_id = d.id
      and (not h.reported_by_bank or exists (
        select 1 from holdings kept
        where kept.security_id = d.kept_id and kept.account_id = h.account_id
          and kept.date = h.date and kept.reported_by_bank
      ))
    """)

    execute("""
    delete from holdings kept
    using duplicates d, holdings h
    where kept.security_id = d.kept_id and h.security_id = d.id
      and kept.account_id = h.account_id and kept.date = h.date
    """)

    for table <- ~w(holdings trades) do
      execute("""
      update #{table} t set security_id = d.kept_id from duplicates d where t.security_id = d.id
      """)
    end

    execute("delete from security_prices where security_id in (select id from duplicates)")
    execute("delete from securities where id in (select id from duplicates)")
  end

  defp replace_holdings do
    execute("create extension if not exists btree_gist")

    execute("""
    create table bank_holdings (
      account_id uuid not null references accounts on delete cascade,
      date date not null,
      security_id uuid not null references securities,
      quantity numeric not null,
      price numeric not null,
      amount numeric not null,
      average_cost numeric,
      primary key (account_id, date, security_id)
    )
    """)

    execute("""
    insert into bank_holdings (account_id, date, security_id, quantity, price, amount, average_cost)
    select account_id, date, security_id, qty, price, amount,
           case when cost_basis_source = 'provider' then cost_basis end
    from holdings
    where reported_by_bank
    """)

    # A range without an end reaches the last day that was calculated.
    execute("""
    create table positions (
      account_id uuid not null references accounts on delete cascade,
      security_id uuid not null references securities,
      held_during daterange not null,
      quantity numeric not null check (quantity <> 0),
      average_cost numeric,
      primary key (account_id, security_id, held_during without overlaps)
    )
    """)

    execute("drop table holdings")
    execute("drop type cost_basis_source")

    # The next sync calculates the positions.
    execute("update accounts set history_valid_until = null")
  end

  defp drop_unread_timestamps do
    for table <- ~w(
          balances budget_categories categories imports rejected_transfers retirement_plan_accounts
          retirement_plan_streams retirement_plans securities security_prices security_splits trades
          transfers valuations
        ) do
      execute("alter table #{table} drop column updated_at")
    end
  end

  defp unlink_changed_transfers do
    execute("""
    create function unlink_transfer_of_transaction() returns trigger language plpgsql as $$
    begin
      delete from transfers where new.id in (inflow_transaction_id, outflow_transaction_id);
      return null;
    end $$
    """)

    execute("""
    create trigger transactions_amount_changed
    after update of amount on transactions
    for each row when (old.amount <> new.amount)
    execute function unlink_transfer_of_transaction()
    """)

    execute("""
    create function make_unlinked_transactions_standard() returns trigger language plpgsql as $$
    begin
      update transactions t
      set kind = 'standard',
          edited_fields = array_remove(t.edited_fields, 'kind'),
          updated_at = now()
      from old_rows transfer
      where t.id in (transfer.inflow_transaction_id, transfer.outflow_transaction_id);
      return null;
    end $$
    """)

    execute("""
    create trigger transfers_deleted
    after delete on transfers
    referencing old table as old_rows
    for each statement execute function make_unlinked_transactions_standard()
    """)
  end

  # Deferred, because parts are replaced by deleting and inserting them one by one.
  defp check_split_totals do
    execute("""
    create function check_split_total() returns trigger language plpgsql as $$
    declare
      original_ids uuid[] := case tg_op
        when 'DELETE' then array[old.split_from_id]
        else array[new.id, new.split_from_id]
      end;
    begin
      if exists (
        select 1
        from transactions original
        join transactions part on part.split_from_id = original.id
        where original.id = any(original_ids)
        group by original.id
        having sum(part.amount) <> original.amount
      ) then
        raise exception 'The parts of a split transaction do not add up to its amount'
          using errcode = 'check_violation';
      end if;
      return null;
    end $$
    """)

    for {event, condition} <- [
          {"insert", "new.split_from_id is not null"},
          {"delete", "old.split_from_id is not null"},
          {"update of amount", "old.amount <> new.amount"}
        ] do
      execute("""
      create constraint trigger transactions_check_split_total_after_#{event |> String.split() |> hd()}
      after #{event} on transactions
      deferrable initially deferred
      for each row when (#{condition})
      execute function check_split_total()
      """)
    end
  end

  # `accounts.history_valid_until` must be before the first day that changed.
  defp lower_history_valid_until_after_changes do
    execute("""
    create function lower_history_valid_until(account_ids uuid[], dates date[]) returns void
    language sql as $$
      update accounts a
      set history_valid_until = changed.first_date - 1
      from (
        select account_id, min(date) as first_date
        from unnest(account_ids, dates) as row (account_id, date)
        group by account_id
      ) changed
      where a.id = changed.account_id and a.history_valid_until >= changed.first_date
    $$
    """)

    execute("""
    create function lower_history_valid_until_of_changed_rows() returns trigger
    language plpgsql as $$
    begin
      if tg_op <> 'INSERT' then
        perform lower_history_valid_until(array_agg(account_id), array_agg(date)) from old_rows;
      end if;
      if tg_op <> 'DELETE' then
        perform lower_history_valid_until(array_agg(account_id), array_agg(date)) from new_rows;
      end if;
      return null;
    end $$
    """)

    # Most updates of transactions only change a name or category.
    execute("""
    create function lower_history_valid_until_of_moved_money() returns trigger
    language plpgsql as $$
    begin
      perform lower_history_valid_until(array_agg(account_id), array_agg(date))
      from (
        (select id, account_id, date, amount, pending from old_rows
         except select id, account_id, date, amount, pending from new_rows)
        union all
        (select id, account_id, date, amount, pending from new_rows
         except select id, account_id, date, amount, pending from old_rows)
      ) changed;
      return null;
    end $$
    """)

    execute("""
    create function lower_history_valid_until_of_changed_prices() returns trigger
    language plpgsql as $$
    declare
      security_ids uuid[];
      dates date[];
    begin
      if tg_op = 'DELETE' then
        select array_agg(security_id), array_agg(date) into security_ids, dates from old_rows;
      else
        select array_agg(security_id), array_agg(date) into security_ids, dates from new_rows;
      end if;

      perform lower_history_valid_until(array_agg(held.account_id), array_agg(changed.first_date))
      from (
        select security_id, min(date) as first_date
        from unnest(security_ids, dates) as row (security_id, date)
        group by security_id
      ) changed
      join (
        select account_id, security_id from trades
        union
        select account_id, security_id from bank_holdings
      ) held using (security_id);
      return null;
    end $$
    """)

    # A split changes the number of shares on every earlier day.
    execute("""
    create function forget_history_after_security_split() returns trigger
    language plpgsql as $$
    begin
      update accounts a set history_valid_until = null
      where exists (
          select 1 from trades t where t.account_id = a.id and t.security_id = new.security_id
        )
        or exists (
          select 1 from bank_holdings h where h.account_id = a.id and h.security_id = new.security_id
        );
      return null;
    end $$
    """)

    execute("""
    create trigger security_splits_change_history
    after insert on security_splits
    for each row execute function forget_history_after_security_split()
    """)

    for table <- ~w(transactions trades valuations bank_holdings security_prices),
        {event, rows} <- [
          {"insert", "new table as new_rows"},
          {"update", "old table as old_rows new table as new_rows"},
          {"delete", "old table as old_rows"}
        ] do
      function =
        case {table, event} do
          {"security_prices", _} -> "lower_history_valid_until_of_changed_prices"
          {"transactions", "update"} -> "lower_history_valid_until_of_moved_money"
          _ -> "lower_history_valid_until_of_changed_rows"
        end

      execute("""
      create trigger #{table}_#{event}_changes_history
      after #{event} on #{table}
      referencing #{rows}
      for each statement execute function #{function}()
      """)
    end
  end
end
