defmodule Sense.CardCredits do
  @moduledoc """
  What a credit card gave back in statement credits and rewards, next to its annual
  fee. Both are recognized by their names. With `Sense.CardRewards` terms, the rewards
  count when they're earned instead of when they're redeemed.
  """

  alias Sense.{CardRewards, Repo}

  @doc """
  The last `limit` membership years, oldest first, each from one annual fee until the
  next. Credits have an amount for each of those years. Excluded transactions count,
  because a fee that's spread over the year is excluded. A card without a fee has
  calendar years, once it has reward terms.
  """
  def by_membership_year(account_id, limit) do
    terms = CardRewards.get_terms(account_id)

    {fees, credits} =
      """
      select date, name, amount
      from transactions
      where account_id = $1
        and split_from_id is null
        and not pending
        and flow <> 'transfer'
        and (amount > 0 and name ~* '\\m(membership|annual) fee\\M'
             or amount < 0 and name ~* '\\m(credit|reimbursement|reward)s?\\M')
      order by date, created_at
      """
      |> Repo.rows!([account_id])
      |> Enum.split_with(&Decimal.positive?(&1.amount))

    purchases =
      if terms,
        do:
          account_id |> CardRewards.list_purchases_and_refunds() |> CardRewards.with_points(terms),
        else: []

    year_starts = if fees == [], do: calendar_year_starts(purchases), else: fees
    next_dates = year_starts |> Enum.map(& &1.date) |> Enum.drop(1) |> Enum.concat([nil])

    years =
      year_starts
      |> Enum.zip_with(next_dates, fn start, next_date ->
        %{from: start.date, until: next_date, fee: start.amount}
      end)
      |> Enum.take(-limit)

    credits =
      for {_, same} <-
            credits
            |> Enum.reject(&(terms != nil and redeemed_rewards?(&1.name)))
            |> Enum.group_by(&String.downcase(credit_name(&1.name))),
          amounts = Enum.map(years, &total_in_year(same, &1)),
          Enum.any?(amounts, &Decimal.positive?/1),
          do: %{name: credit_name(hd(same).name), amounts: amounts}

    points = if terms, do: Enum.map(years, &points_in_year(purchases, &1))
    values = if terms, do: Enum.map(points, &CardRewards.value(&1, terms))

    %{
      years: years,
      terms: terms,
      credits: Enum.sort_by(credits, &sum(&1.amounts), {:desc, Decimal}),
      points: points,
      rewards: values,
      totals:
        for {_, index} <- Enum.with_index(years) do
          credits
          |> sum_of_year(index)
          |> Decimal.add(if values, do: Enum.at(values, index), else: 0)
        end
    }
  end

  defp calendar_year_starts([]), do: []

  defp calendar_year_starts(purchases) do
    for year <- hd(purchases).date.year..List.last(purchases).date.year,
        do: %{date: Date.new!(year, 1, 1), amount: Decimal.new(0)}
  end

  defp redeemed_rewards?(name), do: name =~ ~r/\b(rewards?|redemption|points)\b/i

  defp points_in_year(purchases, year),
    do: purchases |> Enum.filter(&in_year?(&1, year)) |> Enum.map(& &1.points) |> sum()

  # Drops the merchant from names such as "Uber - Platinum Uber One Credit".
  defp credit_name(name), do: name |> String.split(" - ") |> List.last()

  defp total_in_year(credits, year) do
    for credit <- credits,
        in_year?(credit, year),
        reduce: Decimal.new(0),
        do: (total -> Decimal.sub(total, credit.amount))
  end

  defp in_year?(%{date: date}, year) do
    not Date.before?(date, year.from) and (year.until == nil or Date.before?(date, year.until))
  end

  defp sum_of_year(credits, index), do: credits |> Enum.map(&Enum.at(&1.amounts, index)) |> sum()

  defp sum(amounts), do: Enum.reduce(amounts, Decimal.new(0), &Decimal.add/2)
end
