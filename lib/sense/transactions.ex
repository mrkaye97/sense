defmodule Sense.Transactions do
  alias Sense.Repo

  defmodule Filters do
    @moduledoc """
    A nil field doesn't filter. Without a sort, the newest come first. `category_id`
    can also be a list, to find transactions in any of them.
    """
    defstruct [:search, :account_id, :category_id, :type, :from, :to, :sort]

    @types ~w(expense income transfer)
    @sorts ~w(date_asc amount_desc amount_asc name_asc name_desc)

    def from_params(params) do
      %__MODULE__{
        search: text(params["search"]),
        account_id: text(params["account_id"]),
        category_id: text(params["category_id"]),
        type: if(params["type"] in @types, do: params["type"]),
        from: date(params["from"]),
        to: date(params["to"]),
        sort: if(params["sort"] in @sorts, do: params["sort"])
      }
    end

    def to_params(%__MODULE__{} = filters) do
      for {key, value} when value != nil <- Map.from_struct(filters),
          into: %{},
          do: {to_string(key), to_string(value)}
    end

    defp text(value) when is_binary(value) do
      case String.trim(value) do
        "" -> nil
        trimmed -> trimmed
      end
    end

    defp text(_), do: nil

    defp date(value) when is_binary(value) do
      case Date.from_iso8601(value) do
        {:ok, date} -> date
        {:error, _} -> nil
      end
    end

    defp date(_), do: nil
  end

  @matching_transactions """
  from transactions t
  join accounts a on a.id = t.account_id
  left join categories c on c.id = t.category_id
  where a.user_id = $7::text::uuid
    and a.status = 'active'
    and not exists (select 1 from transactions part where part.split_from_id = t.id)
    and ($1::text is null
         or position(lower($1) in lower(t.name)) > 0
         or position(lower($1) in lower(t.notes)) > 0)
    and ($2::text is null or a.id::text = $2)
    and ($3::text[] is null
         or c.id::text = any($3)
         or c.parent_id::text = any($3)
         or ('uncategorized' = any($3) and c.id is null and t.kind not in ('funds_movement', 'cc_payment')
             and not #{Sense.Accounts.investment_transfer_sql()}))
    and ($4::text is null
         or $4 = case when t.kind in ('funds_movement', 'cc_payment', 'investment_contribution')
                           or #{Sense.Accounts.investment_transfer_sql()} then 'transfer'
                      when t.amount < 0 then 'income'
                      else 'expense' end)
    and ($5::date is null or t.date >= $5)
    and ($6::date is null or t.date <= $6)
  """

  def list(user_id, %Filters{} = filters, limit, offset) do
    Repo.rows!(
      """
      select t.id::text, t.date, t.name, t.amount, t.excluded, 'Transaction' as type,
             a.id::text as account_id, a.name as account_name, a.type as account_type,
             t.category_id::text, c.name as category_name, c.color as category_color,
             t.merchant_name, nullif(trim(t.notes), '') as notes, t.kind, t.pending, t.created_at, t.updated_at
      #{@matching_transactions}
      order by #{order_sql(filters.sort)}
      limit $8 offset $9
      """,
      sql_params(user_id, filters) ++ [limit, offset]
    )
  end

  @newest_first "t.date desc, t.created_at desc, t.id desc"

  # Amounts are ordered by size, whether money went in or out.
  defp order_sql(nil), do: @newest_first
  defp order_sql("date_asc"), do: "t.date, t.created_at, t.id"
  defp order_sql("amount_desc"), do: "abs(t.amount) desc, #{@newest_first}"
  defp order_sql("amount_asc"), do: "abs(t.amount), #{@newest_first}"
  defp order_sql("name_asc"), do: "lower(t.name), #{@newest_first}"
  defp order_sql("name_desc"), do: "lower(t.name) desc, #{@newest_first}"

  @doc """
  The number of matches, and income and expenses among them. The amounts leave
  out transfers, excluded transactions, and retirement and health accounts.
  Future transactions only count when the date filters ask for them.
  """
  def totals(user_id, %Filters{} = filters) do
    [totals] =
      Repo.rows!(
        """
        select count(*) as count,
               coalesce(-sum(t.amount) filter (where t.amount < 0 and #{counted_in_totals()}), 0) as income,
               coalesce(sum(t.amount) filter (where t.amount > 0 and #{counted_in_totals()}), 0) as expenses
        #{@matching_transactions}
        """,
        sql_params(user_id, filters) ++ [Sense.Today.date(user_id)]
      )

    totals
  end

  defp counted_in_totals do
    """
    not t.excluded
    and t.kind not in ('funds_movement', 'cc_payment', 'investment_contribution')
    and not #{Sense.Accounts.investment_transfer_sql()}
    and (t.date <= $8 or $6::date is not null or $5::date > $8)
    and #{Sense.Accounts.not_retirement_or_health_account_sql()}
    """
  end

  def list_merchant_names(user_id) do
    """
    select t.merchant_name as name
    from transactions t
    join accounts a on a.id = t.account_id
    where a.user_id = $1::text::uuid and t.merchant_name is not null
    group by t.merchant_name
    order by lower(t.merchant_name)
    """
    |> Repo.rows!([user_id])
    |> Enum.map(& &1.name)
  end

  defp sql_params(user_id, filters) do
    [
      filters.search,
      filters.account_id,
      filters.category_id && List.wrap(filters.category_id),
      filters.type,
      filters.from,
      filters.to,
      user_id
    ]
  end
end
