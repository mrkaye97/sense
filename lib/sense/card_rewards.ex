defmodule Sense.CardRewards do
  @moduledoc """
  An estimate of the points or cash back that a credit card's purchases earned, from
  rates that the person enters.

  The terms have `cents_per_point`, which is nil for cash back, and `rates`. A rate is
  points per dollar, or percent back. It's for the merchants in `names`, for a category,
  or, with neither, for everything else. A merchant's rate comes before a category's,
  and otherwise the highest rate counts.
  """

  alias Sense.{Categories, Repo, TransactionEditing}

  @zero Decimal.new(0)

  @doc "The card's terms, or nil when they haven't been entered."
  def get_terms(account_id) do
    [%{reward_terms: terms}] =
      Repo.rows!("select reward_terms from accounts where id = $1", [account_id])

    if terms do
      %{
        cents_per_point: decimal(terms["cents_per_point"]),
        rates:
          for rate <- terms["rates"] do
            %{
              rate: decimal(rate["rate"]),
              category_id: rate["category_id"],
              names: rate["names"],
              yearly_limit: decimal(rate["yearly_limit"])
            }
          end
      }
    end
  end

  defp decimal(nil), do: nil
  defp decimal(text), do: Decimal.new(text)

  @doc "Saves the terms from the form's text. No rates removes the terms."
  def save_terms(user_id, account_id, cents_per_point, rates) do
    with {:ok, cents_per_point} <- parse_optional(cents_per_point),
         {:ok, rates} <- parse_rates(rates),
         :ok <- check_categories(user_id, rates) do
      terms = if rates != [], do: %{cents_per_point: cents_per_point, rates: rates}

      Repo.query!(
        """
        update accounts set reward_terms = $3, updated_at = now()
        where id = $1 and user_id = $2 and type = 'CreditCard'
        """,
        [account_id, user_id, terms]
      )

      {:ok, nil}
    end
  end

  defp parse_rates(rates) do
    Enum.reduce_while(rates, {:ok, []}, fn rate, {:ok, parsed} ->
      with {:ok, number} <- TransactionEditing.parse_amount(rate.rate),
           {:ok, yearly_limit} <- parse_optional(rate.yearly_limit) do
        names =
          rate.names |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))

        {:cont,
         {:ok,
          parsed ++
            [
              %{
                rate: number,
                category_id: if(rate.category_id != "", do: rate.category_id),
                names: names,
                yearly_limit: yearly_limit
              }
            ]}}
      else
        error -> {:halt, error}
      end
    end)
  end

  defp parse_optional(text) do
    if String.trim(text) == "", do: {:ok, nil}, else: TransactionEditing.parse_amount(text)
  end

  defp check_categories(user_id, rates) do
    if Categories.all_allowed?(user_id, Enum.map(rates, & &1.category_id)),
      do: :ok,
      else: {:error, "Choose a category from the list."}
  end

  @doc """
  The card's purchases, and refunds as negative amounts, oldest first. Excluded ones
  count, because they still earned points.
  """
  def list_purchases_and_refunds(account_id) do
    Repo.rows!(
      """
      select t.date, t.name, t.merchant_name, t.amount, t.category_id, c.parent_id
      from transactions t
      left join categories c on c.id = t.category_id
      where t.account_id = $1
        and t.split_from_id is null
        and not t.pending
        and t.flow <> 'transfer'
        and t.name !~* '\\m((membership|annual|late|transaction) fee|interest charge)'
        and (t.amount > 0 or t.name !~* '\\m(credit|reimbursement|reward)s?\\M')
      order by t.date, t.created_at, t.id
      """,
      [account_id]
    )
  end

  @doc """
  Adds the points, or cents back, that each purchase earned. Spending above a rate's
  limit for the calendar year earns the rate for everything else.
  """
  def with_points(purchases, terms) do
    everything_else = terms.rates |> Enum.filter(&everything_else?/1) |> highest()

    {purchases, _} =
      Enum.map_reduce(purchases, %{}, fn purchase, spent_at_rate ->
        rate = rate_for(purchase, terms.rates)
        key = {rate, purchase.date.year}
        before = Map.get(spent_at_rate, key, @zero)
        spent = Decimal.add(before, purchase.amount)

        within_limit =
          if rate.yearly_limit,
            do:
              Decimal.sub(
                Decimal.min(spent, rate.yearly_limit),
                Decimal.min(before, rate.yearly_limit)
              ),
            else: purchase.amount

        points =
          Decimal.add(
            Decimal.mult(within_limit, rate.rate),
            Decimal.mult(Decimal.sub(purchase.amount, within_limit), everything_else.rate)
          )

        {Map.put(purchase, :points, points), Map.put(spent_at_rate, key, spent)}
      end)

    purchases
  end

  defp rate_for(purchase, rates) do
    words = words(purchase.name <> " " <> (purchase.merchant_name || ""))

    for_merchant =
      Enum.filter(rates, fn rate -> Enum.any?(rate.names, &String.contains?(words, words(&1))) end)

    for_category =
      Enum.filter(
        rates,
        &(&1.category_id && &1.category_id in [purchase.category_id, purchase.parent_id])
      )

    [for_merchant, for_category, Enum.filter(rates, &everything_else?/1)]
    |> Enum.find([], &(&1 != []))
    |> highest()
  end

  defp everything_else?(rate), do: rate.names == [] and rate.category_id == nil

  defp highest([]), do: %{rate: @zero, yearly_limit: nil}
  defp highest(rates), do: Enum.max_by(rates, & &1.rate, Decimal)

  # Spaces around every word keep "SAS" from matching "Sashimi".
  defp words(text),
    do:
      " " <>
        (text |> String.downcase() |> String.replace(~r/[^\p{L}\p{N}]+/u, " ") |> String.trim()) <>
        " "

  @doc "What points are worth in dollars."
  def value(points, terms),
    do: points |> Decimal.mult(terms.cents_per_point || 1) |> Decimal.div(100)
end
