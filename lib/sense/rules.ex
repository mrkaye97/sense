defmodule Sense.Rules do
  @moduledoc """
  Rules change transactions that match their conditions. They run in order. The
  first rule that matches a transaction decides a field, and later rules leave
  that field alone. Fields a person has edited are never changed.

  After the rules, missing merchants are copied from nearly identical names, and
  missing categories are guessed from earlier transactions.
  """

  alias Sense.{
    AutomaticFieldChanges,
    Categories,
    CategoryClassifier,
    MerchantMatcher,
    Repo,
    RuleConditions,
    Splits,
    TransactionEditing
  }

  @activity_labels [
    "Buy",
    "Sell",
    "Sweep In",
    "Sweep Out",
    "Dividend",
    "Reinvestment",
    "Interest",
    "Fee",
    "Transfer",
    "Contribution",
    "Withdrawal",
    "Exchange",
    "Other"
  ]
  # Each is a column of `rules`.
  @actions [
    :set_category_id,
    :set_name,
    :set_merchant_name,
    :set_investment_activity_label,
    :exclude,
    :spread_over_year
  ]
  @maximum_examples 5000
  @days_before_own_labels_count 90

  def activity_labels, do: @activity_labels

  @doc """
  All rules in order. `groups` is explained in `Sense.RuleConditions`. `actions`
  has only the changes that the rule makes.
  """
  def list(user_id) do
    for rule <-
          Repo.rows!(
            """
            select id, name, active, conditions as groups, #{Enum.join(@actions, ", ")},
                   row_number() over (order by position, created_at, id) as position
            from rules
            where user_id = $1
            order by position
            """,
            [user_id]
          ) do
      {actions, rule} = Map.split(rule, @actions)

      Map.merge(rule, %{
        groups: Enum.map(rule.groups, fn group -> Enum.map(group, &condition/1) end),
        actions: Map.reject(actions, fn {_, value} -> value in [nil, false] end)
      })
    end
  end

  defp condition(%{"type" => type, "operator" => operator, "value" => value}),
    do: %{type: type, operator: operator, value: value}

  def get(user_id, id), do: Enum.find(list(user_id), &(&1.id == id))

  @doc """
  Creates a rule, or replaces the one with `rule.id`. The position is the rule's
  place in the list, starting at 1.
  """
  def save(user_id, rule) do
    with :ok <- validate(user_id, rule) do
      Repo.transact(fn ->
        [%{id: id}] =
          Repo.rows!(
            """
            insert into rules (
              id, user_id, name, active, position, conditions, set_category_id, set_name,
              set_merchant_name, set_investment_activity_label, exclude, spread_over_year
            )
            values (coalesce($1, gen_random_uuid()), $2, $3, true, 0, $4, $5, $6, $7, $8, $9, $10)
            on conflict (id) do update
            set name = excluded.name, conditions = excluded.conditions,
                set_category_id = excluded.set_category_id, set_name = excluded.set_name,
                set_merchant_name = excluded.set_merchant_name,
                set_investment_activity_label = excluded.set_investment_activity_label,
                exclude = excluded.exclude, spread_over_year = excluded.spread_over_year,
                updated_at = now()
            returning id
            """,
            [
              rule.id,
              user_id,
              rule.name,
              rule.groups,
              rule.actions[:set_category_id],
              rule.actions[:set_name],
              rule.actions[:set_merchant_name],
              rule.actions[:set_investment_activity_label],
              Map.has_key?(rule.actions, :exclude),
              Map.has_key?(rule.actions, :spread_over_year)
            ]
          )

        move(user_id, id, rule.position)
        {:ok, id}
      end)
    end
  end

  def set_active(id, active) do
    Repo.query!("update rules set active = $2, updated_at = now() where id = $1", [
      id,
      active
    ])
  end

  def delete(user_id, id) do
    Repo.query!("delete from rules where user_id = $1 and id = $2", [
      user_id,
      id
    ])
  end

  defp validate(user_id, rule) do
    conditions = List.flatten(rule.groups)

    cond do
      conditions == [] ->
        {:error, "Add a condition."}

      rule.actions == %{} ->
        {:error, "Choose at least one change."}

      not Categories.all_allowed?(user_id, [rule.actions[:set_category_id]]) ->
        {:error, "Choose a category from the list."}

      true ->
        Enum.find_value(conditions, :ok, &condition_error/1)
    end
  end

  defp condition_error(%{operator: operator}) when operator in ["is_null", "is_not_null"], do: nil

  defp condition_error(%{value: value} = condition) do
    cond do
      value in [nil, ""] ->
        {:error, "Give every condition a value."}

      condition.type == "transaction_amount" and Decimal.parse(value) |> valid_number?() == false ->
        {:error, "“#{value}” isn't a number."}

      condition.operator == "matches_regex" and
          match?({:error, _}, Repo.query("select '' ~* $1::text", [value])) ->
        {:error, "“#{value}” isn't a valid regular expression."}

      true ->
        nil
    end
  end

  defp valid_number?({%Decimal{coef: coefficient}, ""}) when is_integer(coefficient), do: true
  defp valid_number?(_), do: false

  @doc "Puts the rule at this place in the list, starting at 1."
  def move(user_id, id, position) do
    Repo.query!(
      """
      with others as (
        select id, row_number() over (order by position, created_at, id) as place
        from rules where user_id = $3 and id <> $1
      ),
      places as (
        select id, case when place >= $2 then place + 1 else place end as place from others
        union all
        select $1::uuid, least($2::bigint, (select count(*) + 1 from others))
      )
      update rules set position = places.place, updated_at = now()
      from places
      where places.id = rules.id and rules.user_id = $3 and rules.position <> places.place
      """,
      [id, position, user_id]
    )
  end

  @doc "A changed rule makes every transaction count as changed."
  def run_on_changed_transactions(user_id) do
    changed =
      Repo.rows!(
        """
        select id
        from transactions
        where user_id = $1
          and (rules_checked_at is null
               or rules_checked_at < (select max(updated_at) from rules where user_id = $1))
        """,
        [user_id]
      )

    if changed == [], do: 0, else: run(user_id, Enum.map(changed, & &1.id))
  end

  @doc """
  Runs all active rules, on the given transactions or on all of them. Returns the
  number of changes.
  """
  def run(user_id, transaction_ids \\ nil) do
    {:ok, changes} =
      Repo.transact(
        fn ->
          Repo.query!("select pg_advisory_xact_lock(hashtext('run rules'))")

          {results, _} =
            list(user_id)
            |> Enum.filter(& &1.active)
            |> Enum.map_reduce(%{}, fn rule, decided ->
              matching_ids = matching_transaction_ids(user_id, rule, transaction_ids)

              rule.actions
              |> Map.delete(:spread_over_year)
              |> Enum.reduce({{rule, matching_ids, 0}, decided}, fn {type, value},
                                                                    {{_, _, count}, decided} ->
                field = field(type)

                undecided_ids =
                  MapSet.difference(matching_ids, Map.get(decided, field, MapSet.new()))

                changed = apply_action(user_id, type, value, MapSet.to_list(undecided_ids))

                decided =
                  Map.update(decided, field, matching_ids, &MapSet.union(&1, matching_ids))

                {{rule, matching_ids, count + changed}, decided}
              end)
            end)

          all_ids =
            user_id
            |> matching_transaction_ids(%{groups: []}, transaction_ids)
            |> MapSet.to_list()

          # The guess also looks at the merchant.
          copied = copy_similar_merchants(user_id, all_ids)
          guessed = guess_categories(user_id, all_ids)

          # The parts copy the original's name and category, so every rule has to
          # finish changing those first.
          changes =
            for {rule, matching_ids, count} <- results do
              if rule.actions[:spread_over_year],
                do: count + spread_over_year(user_id, MapSet.to_list(matching_ids)),
                else: count
            end

          Repo.query!(
            """
            update transactions set rules_checked_at = now()
            where user_id = $1 and ($2::uuid[] is null or id = any($2))
            """,
            [user_id, transaction_ids]
          )

          {:ok, copied + guessed + Enum.sum(changes)}
        end,
        timeout: :timer.minutes(2)
      )

    changes
  end

  def matching_transaction_ids(user_id, rule, transaction_ids \\ nil) do
    {conditions, params} = RuleConditions.to_sql(rule.groups, 3)

    """
    select t.id
    from transactions t
    join accounts a on a.id = t.account_id
    where t.user_id = $1
      and a.disabled_at is null
      and not exists (select 1 from transactions part where part.split_from_id = t.id)
      and ($2::uuid[] is null or t.id = any($2))
      and #{conditions}
    """
    |> Repo.rows!([user_id, transaction_ids | params])
    |> MapSet.new(& &1.id)
  end

  defp spread_over_year(user_id, ids) do
    """
    select t.id
    from transactions t
    where t.id = any($1)
      and not t.excluded
      and 'excluded' <> all(t.edited_fields)
    """
    |> Repo.rows!([ids])
    |> Enum.map(&TransactionEditing.get(user_id, &1.id))
    |> Enum.filter(&Splits.splittable?/1)
    |> Enum.map(&({:ok, _} = Splits.spread_over_year(user_id, &1.id)))
    |> length()
  end

  defp field(:set_category_id), do: "category_id"
  defp field(:set_name), do: "name"
  defp field(:set_merchant_name), do: "merchant_name"
  defp field(:exclude), do: "excluded"
  defp field(:set_investment_activity_label), do: "investment_activity_label"

  defp apply_action(_user_id, _type, _value, []), do: 0

  defp apply_action(_user_id, :set_category_id, category_id, ids),
    do:
      AutomaticFieldChanges.set_field(
        "category_id",
        "uuid",
        "rule",
        Enum.map(ids, &{&1, category_id})
      )

  defp apply_action(_user_id, :set_investment_activity_label, label, ids),
    do:
      AutomaticFieldChanges.set_field(
        "investment_activity_label",
        "investment_activity",
        "rule",
        Enum.map(ids, &{&1, label})
      )

  defp apply_action(_user_id, :set_name, name, ids),
    do:
      AutomaticFieldChanges.set_field(
        "name",
        "text",
        "rule",
        Enum.map(ids, &{&1, name})
      )

  defp apply_action(_user_id, :set_merchant_name, merchant_name, ids),
    do:
      AutomaticFieldChanges.set_field(
        "merchant_name",
        "text",
        "rule",
        Enum.map(ids, &{&1, merchant_name})
      )

  defp apply_action(_user_id, :exclude, _, ids),
    do:
      AutomaticFieldChanges.set_field(
        "excluded",
        "boolean",
        "rule",
        Enum.map(ids, &{&1, "true"})
      )

  defp copy_similar_merchants(user_id, ids) do
    unknown =
      Repo.rows!(
        """
        select t.id, t.name
        from transactions t
        where t.id = any($1)
          and t.merchant_name is null
          and t.kind not in ('funds_movement', 'cc_payment', 'investment_contribution')
          and 'merchant_name' <> all(t.edited_fields)
        """,
        [ids]
      )

    if unknown == [] do
      0
    else
      index =
        """
        select t.name, t.merchant_name
        from transactions t
        where t.user_id = $2
          and t.merchant_name is not null
          and t.kind not in ('funds_movement', 'cc_payment', 'investment_contribution')
          and not #{recently_set_by_sql("similar", "merchant_name_set_by", "merchant_name")}
        order by t.created_at desc, t.id desc
        limit $1
        """
        |> Repo.rows!([@maximum_examples, user_id])
        |> Enum.map(&{&1.name, &1.merchant_name})
        |> MerchantMatcher.index()

      found =
        for transaction <- unknown,
            merchant_name = MerchantMatcher.find(index, transaction.name),
            do: {transaction.id, merchant_name}

      AutomaticFieldChanges.set_field("merchant_name", "text", "similar", found)
    end
  end

  defp guess_categories(user_id, ids) do
    uncategorized =
      Repo.rows!(
        """
        select t.id, t.amount, #{classifier_text_sql()} as text
        from transactions t
        where t.id = any($1)
          and t.category_id is null
          and not t.excluded
          and t.kind not in ('funds_movement', 'cc_payment')
          and 'category_id' <> all(t.edited_fields)
        """,
        [ids]
      )

    if uncategorized == [] do
      0
    else
      model =
        """
        select t.category_id, t.amount, #{classifier_text_sql()} as text
        from transactions t
        where t.user_id = $2
          and t.category_id is not null
          and not #{recently_set_by_sql("bayes", "category_set_by", "category_id")}
        order by t.created_at desc, t.id desc
        limit $1
        """
        |> Repo.rows!([@maximum_examples, user_id])
        |> CategoryClassifier.train()

      found =
        for transaction <- uncategorized,
            category_id = CategoryClassifier.classify(model, transaction.text, transaction.amount),
            do: {transaction.id, category_id}

      AutomaticFieldChanges.set_field("category_id", "uuid", "bayes", found)
    end
  end

  defp classifier_text_sql, do: "concat_ws(' ', t.name, t.notes, t.merchant_name)"

  # The classifier and the matcher don't learn from their own recent results. An
  # older result that nobody corrected counts as right.
  defp recently_set_by_sql(source, set_by_column, field) do
    """
    (t.#{set_by_column} is not distinct from '#{source}'
     and '#{field}' <> all(t.edited_fields)
     and t.created_at > now() - interval '#{@days_before_own_labels_count} days')
    """
  end
end
