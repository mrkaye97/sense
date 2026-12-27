defmodule Sense.TransactionWarnings do
  @moduledoc """
  Charges that look wrong: one that appears twice, a monthly payment that didn't
  come, or one that costs more than before. They're found again each time, so only
  the ones a person dismissed are stored.
  """

  alias Sense.Repo

  @days_looked_at 200
  @days_shown 45
  @days_late 10
  @smallest_duplicate 20
  @smallest_price_increase 2
  @rent_category "Mortgage / Rent"

  @doc "The warnings nobody dismissed, newest first."
  def list(user_id, today) do
    dismissed =
      """
      select d.transaction_id, d.kind
      from dismissed_transaction_warnings d
      join transactions t on t.id = d.transaction_id
      where t.user_id = $1
      """
      |> Repo.rows!([user_id])
      |> MapSet.new(&{&1.transaction_id, &1.kind})

    # A charge that's spread over the year is excluded, but its parts aren't charges.
    """
    select t.id, t.date, t.amount, t.name, t.short_name, t.account_id,
           coalesce(parent.name, c.name) as category_name
    from transactions t
    join accounts a on a.id = t.account_id
    left join categories c on c.id = t.category_id
    left join categories parent on parent.id = c.parent_id
    where t.user_id = $1
      and t.date between $2::date - $3::int and $2
      and t.amount > 0
      and t.flow <> 'transfer'
      and not t.pending
      and t.split_from_id is null
      and (not t.excluded
           or exists (select 1 from transactions part where part.split_from_id = t.id))
      and a.type <> 'Investment'
      and a.disabled_at is null
    order by t.date, t.created_at, t.id
    """
    |> Repo.rows!([user_id, today, @days_looked_at])
    |> find(today)
    |> Enum.reject(&MapSet.member?(dismissed, {&1.transaction.id, &1.kind}))
  end

  def dismiss(user_id, transaction_id, kind) do
    Repo.query!(
      """
      insert into dismissed_transaction_warnings (transaction_id, kind)
      select id, $3 from transactions where user_id = $1 and id = $2
      on conflict do nothing
      """,
      [user_id, transaction_id, kind]
    )
  end

  @doc "Expects the charges oldest first."
  def find(charges, today) do
    by_payee = Enum.group_by(charges, &payee/1)

    warnings =
      duplicates(charges) ++
        for {_, charges} <- by_payee,
            warning <- [price_increase(charges)],
            warning != nil,
            do: warning

    recent = Enum.filter(warnings, &(Date.diff(today, &1.transaction.date) <= @days_shown))
    missing = for {_, own} <- by_payee, missing_payment?(own, charges, today), do: missing(own)
    Enum.sort_by(recent ++ missing, & &1.transaction.date, {:desc, Date})
  end

  defp duplicates(charges) do
    for {_, same} <-
          Enum.group_by(charges, &{&1.account_id, &1.name, Decimal.normalize(&1.amount)}),
        [first, second] <- Enum.chunk_every(same, 2, 1, :discard),
        Date.diff(second.date, first.date) <= 1,
        Decimal.gte?(second.amount, @smallest_duplicate),
        do: %{kind: "duplicate", transaction: second}
  end

  defp price_increase(charges) do
    with [first, second, third, latest] <- Enum.take(charges, -4),
         true <- monthly?([first, second, third, latest]),
         true <-
           Decimal.eq?(first.amount, second.amount) and Decimal.eq?(second.amount, third.amount),
         true <- Decimal.gt?(latest.amount, Decimal.mult(third.amount, Decimal.new("1.1"))),
         true <- Decimal.gte?(Decimal.sub(latest.amount, third.amount), @smallest_price_increase) do
      %{kind: "price_increase", transaction: latest, previous_amount: third.amount}
    else
      _ -> nil
    end
  end

  defp missing(own), do: %{kind: "missing", transaction: List.last(own)}

  defp missing_payment?(own, charges, today) do
    last = List.last(own)
    expected = Date.shift(last.date, month: 1)
    days_late = Date.diff(today, expected)

    days_late > @days_late and days_late <= @days_late + @days_shown and
      monthly?(Enum.take(own, -4)) and
      not Enum.any?(charges, &paid_under_another_name?(&1, last))
  end

  defp monthly?([first, _, _, last] = charges) do
    gaps =
      charges
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.map(fn [a, b] -> Date.diff(b.date, a.date) end)

    Enum.all?(gaps, &(&1 in 20..45)) and Date.diff(last.date, first.date) in 80..100
  end

  defp monthly?(_), do: false

  # Banks sometimes change how they write a name, such as from "Hulu" to "HLU*HULUPLUS HULU.COM".
  defp paid_under_another_name?(charge, last) do
    Date.after?(charge.date, last.date) and
      Decimal.gte?(Decimal.mult(charge.amount, 2), last.amount) and
      Decimal.lte?(charge.amount, Decimal.mult(last.amount, 2)) and
      not MapSet.disjoint?(long_words(charge.name), long_words(last.name))
  end

  defp long_words(name),
    do: name |> words() |> Enum.filter(&(String.length(&1) >= 4)) |> MapSet.new()

  # Rent often goes to a person, whose name is also on unrelated payments.
  defp payee(%{category_name: @rent_category}), do: @rent_category

  # A name can start with the merchant, such as "Comcast - COMCAST / XFINITY".
  defp payee(%{name: name}) do
    case name |> String.split(" - ") |> List.last() |> words() |> Enum.take(2) do
      [] -> name
      words -> words
    end
  end

  defp words(name) do
    ~r/\p{L}{3,}/u |> Regex.scan(String.downcase(name)) |> List.flatten()
  end
end
