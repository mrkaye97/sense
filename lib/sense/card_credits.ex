defmodule Sense.CardCredits do
  @moduledoc """
  What a credit card gave back in statement credits and rewards, next to its annual
  fee. Both are recognized by their names.
  """

  alias Sense.Repo

  @doc """
  The last `limit` membership years, oldest first, each from one annual fee until the
  next. Credits have an amount for each of those years. Excluded transactions count,
  because a fee that's spread over the year is excluded.
  """
  def by_membership_year(account_id, limit) do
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

    next_fee_dates = fees |> Enum.map(& &1.date) |> Enum.drop(1) |> Enum.concat([nil])

    years =
      fees
      |> Enum.zip_with(next_fee_dates, fn fee, next_fee_date ->
        %{from: fee.date, next_fee_date: next_fee_date, fee: fee.amount}
      end)
      |> Enum.take(-limit)

    credits =
      for {_, same} <- Enum.group_by(credits, &String.downcase(credit_name(&1.name))),
          amounts = Enum.map(years, &total_in_year(same, &1)),
          Enum.any?(amounts, &Decimal.positive?/1),
          do: %{name: credit_name(hd(same).name), amounts: amounts}

    %{
      years: years,
      credits: Enum.sort_by(credits, &sum(&1.amounts), {:desc, Decimal}),
      totals: for({_, index} <- Enum.with_index(years), do: sum_of_year(credits, index))
    }
  end

  # Drops the merchant from names such as "Uber - Platinum Uber One Credit".
  defp credit_name(name), do: name |> String.split(" - ") |> List.last()

  defp total_in_year(credits, year) do
    for credit <- credits,
        not Date.before?(credit.date, year.from),
        year.next_fee_date == nil or Date.before?(credit.date, year.next_fee_date),
        reduce: Decimal.new(0),
        do: (total -> Decimal.sub(total, credit.amount))
  end

  defp sum_of_year(credits, index), do: credits |> Enum.map(&Enum.at(&1.amounts, index)) |> sum()

  defp sum(amounts), do: Enum.reduce(amounts, Decimal.new(0), &Decimal.add/2)
end
