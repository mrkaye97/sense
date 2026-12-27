defmodule Sense.Retirement do
  @moduledoc "The retirement plan: its settings, spending and income, and what the forecast is based on."

  alias Sense.{Repo, RetirementSimulation, Spending}

  @percentages ~w(safe_withdrawal_rate expected_annual_return savings_rate inflation_rate return_volatility success_target)

  # A SQL condition on the accounts alias `a`, with the plan's id as $1.
  @drawn_on_by_plan """
  (
    a.id in (select account_id from retirement_plan_accounts where retirement_plan_id = $1)
    or not exists (
      select 1
      from retirement_plan_accounts chosen
      join accounts chosen_account on chosen_account.id = chosen.account_id
      where chosen.retirement_plan_id = $1 and chosen_account.disabled_at is null
    )
  )
  """

  def get_plan(user_id) do
    Repo.query!(
      """
      insert into retirement_plans (user_id)
      values ($1)
      on conflict (user_id) do nothing
      """,
      [user_id]
    )

    [plan] =
      Repo.rows!(
        """
        select id, user_id, mode, extract(year from retirement_date)::int as retirement_year,
               birth_year, end_age, safe_withdrawal_rate, expected_annual_return, savings_rate,
               inflation_rate, return_volatility, success_target,
               income_after_retiring, income_after_retiring_until
        from retirement_plans
        where user_id = $1
        """,
        [user_id]
      )

    plan
  end

  def list_streams(plan_id) do
    Repo.rows!(
      """
      select id, kind, name, annual_amount, start_year, end_year, indexed, uncertain, valued_on
      from retirement_plan_streams
      where retirement_plan_id = $1
      order by kind, start_year nulls first, lower(name)
      """,
      [plan_id]
    )
  end

  @doc "Cash and investment accounts, and whether the plan draws on them. It draws on all of them when none is chosen."
  def list_accounts(plan_id) do
    Repo.rows!(
      """
      select a.id, a.name, a.balance,
             exists (
               select 1 from retirement_plan_accounts chosen
               where chosen.account_id = a.id and chosen.retirement_plan_id = $1
             ) as chosen
      from accounts a
      join retirement_plans plan on plan.user_id = a.user_id
      where plan.id = $1
        and a.type in ('Depository', 'Investment')
        and a.disabled_at is null
      order by lower(a.name)
      """,
      [plan_id]
    )
  end

  @doc "The accounts the plan draws on, added up."
  def total_savings(accounts) do
    chosen = Enum.filter(accounts, & &1.chosen)
    total_balance(if(chosen == [], do: accounts, else: chosen))
  end

  @doc """
  What the plan starts from: savings on that day, and income and spending over the twelve
  whole months before it. The savings rate is the share saved of all the money coming in:
  income, paycheck contributions and this year's income in the plan's entries.
  """
  def starting_point(plan, streams, savings, today) do
    this_month = Date.beginning_of_month(today)

    %{income: income, spending: spending} =
      Spending.yearly_income_and_spending(
        plan.user_id,
        Date.shift(this_month, month: -12),
        Date.add(this_month, -1)
      )

    spending = Decimal.to_float(spending)
    yearly_paycheck_contributions = yearly_paycheck_contributions(plan, today)
    yearly_income_in_plan = yearly_income_in_plan(plan, streams, today)
    yearly_spending_added_for_good = yearly_spending_added_for_good(plan, streams, today)
    all_yearly_income = income + yearly_paycheck_contributions + yearly_income_in_plan

    %{
      assets: savings,
      yearly_income: income,
      yearly_paycheck_contributions: yearly_paycheck_contributions,
      yearly_income_in_plan: yearly_income_in_plan,
      all_yearly_income: all_yearly_income,
      yearly_spending: spending,
      savings_rate: plan.savings_rate || share_saved(all_yearly_income, spending),
      yearly_spending_added_for_good: yearly_spending_added_for_good,
      independence_number: (spending + yearly_spending_added_for_good) / plan.safe_withdrawal_rate
    }
  end

  defp yearly_income_in_plan(plan, streams, today) do
    for %{kind: "income", uncertain: false} = stream <- streams,
        today.year >= (stream.start_year || today.year),
        today.year <= (stream.end_year || today.year),
        reduce: 0.0 do
      total -> total + simulation_stream(stream, plan.inflation_rate, today).amount
    end
  end

  # Spending that ends, such as on children, isn't part of the financial independence
  # number, which is what pays for spending forever.
  defp yearly_spending_added_for_good(plan, streams, today) do
    for %{kind: "expense", uncertain: false, end_year: nil} = stream <- streams, reduce: 0.0 do
      total -> total + simulation_stream(stream, plan.inflation_rate, today).amount
    end
  end

  # Before its first balance, an account wasn't paid into yet.
  defp yearly_paycheck_contributions(plan, today) do
    [%{total: total}] =
      Repo.rows!(
        """
        select coalesce(sum(a.paycheck_contribution) * 24, 0)::float as total
        from accounts a
        where a.user_id = $2
          and a.disabled_at is null
          and exists (select 1 from valuations v where v.account_id = a.id and v.date <= $3)
          and #{@drawn_on_by_plan}
        """,
        [plan.id, plan.user_id, today]
      )

    total
  end

  @doc """
  The plan as `Sense.RetirementSimulation` expects it, or nil while something is missing.
  Leaves out the uncertain entries.
  """
  def simulation_plan(plan, streams, starting_point, today) do
    if plan.birth_year && today.year in plan.birth_year..(plan.birth_year + plan.end_age)//1 do
      %{
        as_of: today,
        assets: starting_point.assets,
        # The simulation adds the income in the plan's entries itself, in their own years.
        yearly_savings:
          starting_point.all_yearly_income * starting_point.savings_rate -
            starting_point.yearly_income_in_plan,
        annual_return: plan.expected_annual_return,
        inflation: plan.inflation_rate,
        volatility: plan.return_volatility,
        birth_year: plan.birth_year,
        end_age: plan.end_age,
        streams:
          living_costs(starting_point.yearly_spending) ++
            income_after_retiring(plan) ++
            for(
              stream <- streams,
              not stream.uncertain,
              do: simulation_stream(stream, plan.inflation_rate, today)
            )
      }
    end
  end

  @doc "For each uncertain entry, by id, the plan if only that one happens."
  def simulation_plans_with_uncertain_entry(plan, streams, starting_point, today) do
    for %{uncertain: true} = stream <- streams, into: %{} do
      streams = [%{stream | uncertain: false} | streams]
      {stream.id, simulation_plan(plan, streams, starting_point, today)}
    end
  end

  @doc "Savings on earlier days in the accounts the plan draws on, by date."
  def savings_on(plan_id, dates) do
    """
    select day as date, coalesce(sum((
             select b.balance from balances b
             where b.account_id = a.id and b.date <= day
             order by b.date desc
             limit 1
           )), 0)::float as savings
    from unnest($2::date[]) as day
    join retirement_plans plan on plan.id = $1
    left join accounts a
      on a.user_id = plan.user_id
     and a.type in ('Depository', 'Investment')
     and (a.disabled_at is null or day < a.disabled_at::date)
     and #{@drawn_on_by_plan}
    group by day
    """
    |> Repo.rows!([plan_id, dates])
    |> Map.new(&{&1.date, &1.savings})
  end

  @doc """
  Savings over the last year, next to what this plan would have forecast a year ago. The
  forecast is nil when there was no plan to make then.
  """
  def savings_and_forecast(plan, streams, retirement_year, today) do
    a_year_ago = Date.shift(today, year: -1)
    dates = Enum.map(0..11, &Date.shift(a_year_ago, month: &1)) ++ [today]
    savings = savings_on(plan.id, dates)
    start = starting_point(plan, streams, savings[a_year_ago], a_year_ago)
    simulation_plan = simulation_plan(plan, streams, start, a_year_ago)

    forecast =
      if simulation_plan do
        years = RetirementSimulation.years(simulation_plan, retirement_year)
        Enum.map(dates, &RetirementSimulation.value_on(simulation_plan, years, &1))
      end

    %{savings: Enum.map(dates, &%{date: &1, value: savings[&1]}), forecast: forecast}
  end

  @doc """
  The plan at the end of each of the last quarters, by date, with today's settings and what
  was saved and spent then.
  """
  def simulation_plans_by_quarter(plan, streams, first_date, today) do
    this_quarter = %{today | month: Date.quarter_of_year(today) * 3 - 2, day: 1}

    dates =
      for quarters_ago <- 7..0//-1,
          date = this_quarter |> Date.shift(month: -3 * quarters_ago) |> Date.add(-1),
          not Date.after?(Date.shift(first_date, year: 1), date),
          do: date

    savings = savings_on(plan.id, dates)

    for date <- dates,
        start = starting_point(plan, streams, savings[date], date),
        simulation_plan = simulation_plan(plan, streams, start, date),
        into: %{} do
      {date, simulation_plan}
    end
  end

  def save_settings(plan_id, params) do
    with {:ok, percentages} <- parse_percentages(params),
         {:ok, birth_year} <- parse_year(params["birth_year"]),
         {:ok, retirement_year} <- parse_year(params["retirement_year"]),
         {:ok, end_age} <- parse_end_age(params["end_age"]),
         {:ok, income_after_retiring} <- parse_optional_amount(params["income_after_retiring"]),
         {:ok, income_until} <- parse_year(params["income_after_retiring_until"]) do
      Repo.transact(fn ->
        Repo.query!(
          """
          update retirement_plans
          set mode = $2, birth_year = $3, retirement_date = make_date($4::int, 1, 1), end_age = $5,
              safe_withdrawal_rate = $6, expected_annual_return = $7, savings_rate = $8,
              inflation_rate = $9, return_volatility = $10, success_target = $11,
              income_after_retiring = $12, income_after_retiring_until = $13
          where id = $1
          """,
          [plan_id, params["mode"], birth_year, retirement_year, end_age] ++
            percentages ++ [income_after_retiring, income_until]
        )

        choose_accounts(plan_id, params["account_ids"] || [])
        {:ok, nil}
      end)
    end
  end

  def save_stream(plan_id, stream_id, params, today) do
    with {:ok, amount} <- parse_positive_amount(params["annual_amount"]),
         {:ok, start_year} <- parse_year(params["start_year"]),
         {:ok, end_year} <- parse_year(params["end_year"]),
         :ok <- check_order(params["kind"], start_year, end_year),
         {:ok, name} <- parse_name(params["name"]) do
      one_off = params["kind"] == "one_off"

      values = [
        params["kind"],
        name,
        amount,
        if(one_off, do: start_year || today.year, else: start_year),
        if(one_off, do: nil, else: end_year),
        params["indexed"] == "true",
        today,
        params["uncertain"] == "true"
      ]

      if stream_id do
        # An amount that didn't change keeps the date it was entered on, so it
        # keeps rising with inflation from there.
        Repo.query!(
          """
          update retirement_plan_streams
          set kind = $2, name = $3, annual_amount = $4, start_year = $5, end_year = $6, indexed = $7,
              valued_on = case when annual_amount = $4 and indexed = $7 then valued_on else $8 end,
              uncertain = $9
          where id = $1
          """,
          [stream_id | values]
        )
      else
        Repo.query!(
          """
          insert into retirement_plan_streams
            (retirement_plan_id, kind, name, annual_amount, start_year, end_year, indexed, valued_on, uncertain)
          values ($1, $2, $3, $4, $5, $6, $7, $8, $9)
          """,
          [plan_id | values]
        )
      end

      {:ok, nil}
    end
  end

  def delete_stream(plan_id, stream_id) do
    Repo.query!(
      """
      delete from retirement_plan_streams
      where retirement_plan_id = $1 and id = $2
      """,
      [plan_id, stream_id]
    )
  end

  defp choose_accounts(plan_id, account_ids) do
    Repo.query!(
      "delete from retirement_plan_accounts where retirement_plan_id = $1",
      [plan_id]
    )

    Repo.query!(
      """
      insert into retirement_plan_accounts (retirement_plan_id, account_id)
      select plan.id, a.id
      from retirement_plans plan
      join accounts a on a.user_id = plan.user_id
      where plan.id = $1 and a.id = any($2)
      """,
      [plan_id, account_ids]
    )
  end

  defp total_balance(accounts) do
    accounts
    |> Enum.reduce(Decimal.new(0), &Decimal.add(&1.balance, &2))
    |> Decimal.to_float()
  end

  defp share_saved(income, spending) do
    if income > 0, do: max((income - spending) / income, 0.0), else: 0.0
  end

  defp simulation_stream(stream, inflation, today) do
    amount = Decimal.to_float(stream.annual_amount)

    todays_amount =
      if stream.indexed,
        do: amount * RetirementSimulation.inflation_between(stream.valued_on, today, inflation),
        else: amount

    stream
    |> Map.take([:kind, :start_year, :end_year, :indexed])
    |> Map.merge(%{amount: todays_amount, only_in_retirement: false})
  end

  defp living_costs(yearly_spending) when yearly_spending > 0 do
    [
      %{
        kind: "expense",
        amount: yearly_spending,
        start_year: nil,
        end_year: nil,
        indexed: true,
        only_in_retirement: true
      }
    ]
  end

  defp living_costs(_yearly_spending), do: []

  defp income_after_retiring(%{income_after_retiring: nil}), do: []

  defp income_after_retiring(plan) do
    [
      %{
        kind: "income",
        amount: Decimal.to_float(plan.income_after_retiring),
        start_year: nil,
        end_year: plan.income_after_retiring_until,
        indexed: true,
        only_in_retirement: true
      }
    ]
  end

  defp parse_percentages(params) do
    values = Enum.map(@percentages, &parse_percentage(&1, params[&1]))

    if :error in values,
      do: {:error, "Enter each percentage as a number between 0 and 100."},
      else: {:ok, values}
  end

  defp parse_percentage("savings_rate", ""), do: nil

  defp parse_percentage(field, text) do
    with {percent, ""} <- Decimal.parse(text || ""),
         true <- Decimal.compare(percent, 0) != :lt and Decimal.compare(percent, 100) != :gt,
         false <- field in ~w(safe_withdrawal_rate success_target) and Decimal.equal?(percent, 0) do
      percent |> Decimal.div(100) |> Decimal.to_float()
    else
      _ -> :error
    end
  end

  defp parse_year(blank) when blank in [nil, ""], do: {:ok, nil}

  defp parse_year(text) do
    case Integer.parse(text) do
      {year, ""} when year in 1900..2200 -> {:ok, year}
      _ -> {:error, "Enter each year with four digits."}
    end
  end

  defp parse_end_age(text) do
    case Integer.parse(text || "") do
      {age, ""} when age in 50..120 -> {:ok, age}
      _ -> {:error, "Plan to an age between 50 and 120."}
    end
  end

  defp parse_optional_amount(blank) when blank in [nil, ""], do: {:ok, nil}
  defp parse_optional_amount(text), do: parse_positive_amount(text)

  defp parse_positive_amount(text) do
    with {:ok, amount} <- Sense.TransactionEditing.parse_amount(text) do
      if Decimal.positive?(amount),
        do: {:ok, amount},
        else: {:error, "Enter an amount above zero."}
    end
  end

  defp parse_name(text) do
    case String.trim(text || "") do
      "" -> {:error, "Enter a name."}
      name -> {:ok, name}
    end
  end

  defp check_order(kind, start_year, end_year)
       when kind != "one_off" and is_integer(start_year) and is_integer(end_year) and
              end_year < start_year,
       do: {:error, "The last year is before the first year."}

  defp check_order(_, _, _), do: :ok
end
