defmodule Sense.Transactions do
  alias Sense.Repo

  defmodule Filters do
    @moduledoc """
    A nil field doesn't filter. Without a sort, the newest come first. `category_id`
    can also be a list, to find transactions in any of them. The smallest and largest
    amounts apply whether money went in or out.
    """
    defstruct [
      :search,
      :account_id,
      :category_id,
      :type,
      :from,
      :to,
      :smallest_amount,
      :largest_amount,
      :sort
    ]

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
        smallest_amount: amount(params["smallest_amount"]),
        largest_amount: amount(params["largest_amount"]),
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

    def amount(value) do
      case Sense.TransactionEditing.parse_amount(value) do
        {:ok, amount} -> Decimal.abs(amount)
        {:error, _} -> nil
      end
    end
  end

  @matching_transactions """
  from transactions t
  join accounts a on a.id = t.account_id
  left join transactions purchase on purchase.id = t.repaid_purchase_id
  left join categories c
    on c.id = case when purchase.id is null then t.category_id else purchase.category_id end
  where t.user_id = $7
    and a.disabled_at is null
    and not exists (select 1 from transactions part where part.split_from_id = t.id)
    and ($1::text is null
         or position(lower($1) in lower(t.name)) > 0
         or position(lower($1) in lower(t.notes)) > 0
         or position(lower($1) in lower(t.merchant_name)) > 0
         or $8::numeric in (abs(t.amount), trunc(abs(t.amount))))
    and ($2::text is null or a.id::text = $2)
    and ($3::text[] is null
         or c.id::text = any($3)
         or c.parent_id::text = any($3)
         or ('uncategorized' = any($3) and c.id is null
             and (t.flow <> 'transfer' or t.kind = 'investment_contribution')))
    and ($4::text is null or t.flow::text = $4)
    and ($5::date is null or t.date >= $5)
    and ($6::date is null or t.date <= $6)
    and ($9::numeric is null or abs(t.amount) >= $9)
    and ($10::numeric is null or abs(t.amount) <= $10)
  """

  @doc "A nil limit lists all of them."
  def list(user_id, %Filters{} = filters, limit, offset) do
    Repo.rows!(
      """
      select t.id, t.date, t.name, t.amount, t.excluded, 'Transaction' as type,
             a.id as account_id, a.name as account_name, a.type as account_type,
             c.id as category_id, c.name as category_name, c.color as category_color,
             t.short_name, t.merchant_name, nullif(trim(t.notes), '') as notes, t.kind, t.repaid_purchase_id, t.pending, t.created_at, t.updated_at
      #{@matching_transactions}
      order by #{order_sql(filters.sort)}
      limit $11 offset $12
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
    and t.flow <> 'transfer'
    and (t.date <= $11 or $6::date is not null or $5::date > $11)
    and #{Sense.Accounts.not_retirement_or_health_account_sql()}
    """
  end

  def list_merchant_names(user_id) do
    """
    select merchant_name as name
    from transactions
    where user_id = $1 and merchant_name is not null
    group by merchant_name
    order by lower(merchant_name)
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
      user_id,
      Filters.amount(filters.search),
      filters.smallest_amount,
      filters.largest_amount
    ]
  end
end
