defmodule Sense.ManualAccounts do
  @moduledoc """
  Accounts that no bank reports. A person enters the balance now and then, and money
  that goes from each paycheck straight into a 401(k) is added on paydays. Whatever else
  the balance changed by is growth.
  """

  alias Sense.{AccountHistory, Accounts, Repo, TransactionEditing}

  @types [
    %{subtype: "401k", label: "401(k)", type: "Investment"},
    %{subtype: "roth_401k", label: "Roth 401(k)", type: "Investment"},
    %{subtype: "ira", label: "Traditional IRA", type: "Investment"},
    %{subtype: "roth_ira", label: "Roth IRA", type: "Investment"},
    %{subtype: "hsa", label: "Health savings account", type: "Investment"},
    %{subtype: "brokerage", label: "Brokerage", type: "Investment"},
    %{subtype: "checking", label: "Checking", type: "Depository"},
    %{subtype: "savings", label: "Savings", type: "Depository"},
    %{subtype: "credit_card", label: "Credit card", type: "CreditCard"}
  ]

  def types, do: @types

  @doc "Other accounts are paid into from a bank account, where the money already counted as income."
  def paid_from_paycheck?(subtype), do: subtype in ~w(401k roth_401k)

  def create(user_id, params, today) do
    with %{type: type, subtype: subtype} <- Enum.find(@types, &(&1.subtype == params["subtype"])),
         {:ok, values} <- parse(params, subtype) do
      Repo.transact(fn ->
        [%{id: id}] =
          Repo.rows!(
            """
            insert into accounts (user_id, name, institution_name, type, subtype)
            values ($1, $2, $3, $4, $5)
            returning id
            """,
            [user_id, values.name, values.institution_name, type, subtype]
          )

        Repo.query!(
          """
          insert into valuations (account_id, date, kind, balance)
          values ($1, $2, 'opening_anchor', $3)
          """,
          [id, today, values.balance]
        )

        save_paycheck_contribution(id, values.paycheck_contribution, today)
        AccountHistory.bring_up_to_date(id, today)
        {:ok, id}
      end)
    else
      nil -> {:error, "Choose a type from the list."}
      error -> error
    end
  end

  def update(user_id, account_id, params, today) do
    Repo.transact(fn ->
      add_paycheck_contributions(user_id, today)
      %{bank_id: nil} = account = Accounts.get_account(user_id, account_id)

      with {:ok, values} <- parse(params, account.subtype) do
        Repo.query!(
          "update accounts set name = $2, institution_name = $3, updated_at = now() where id = $1",
          [account_id, values.name, values.institution_name]
        )

        if not Decimal.equal?(values.balance, Decimal.round(account.balance, 2)) do
          Repo.query!(
            """
            insert into valuations (account_id, date, kind, balance)
            values ($1, $2, 'reconciliation', $3)
            on conflict (account_id, date) do update set balance = excluded.balance
            """,
            [account_id, today, values.balance]
          )
        end

        save_paycheck_contribution(account_id, values.paycheck_contribution, today)
        AccountHistory.bring_up_to_date(account_id, today)
        {:ok, account_id}
      end
    end)
  end

  @doc "Adds the contributions of the paydays since the last time, up to and including today."
  def add_paycheck_contributions(user_id, today) do
    {:ok, _} =
      Repo.transact(fn ->
        accounts =
          Repo.rows!(
            """
            select id, paycheck_contribution, contributions_added_until as added_until
            from accounts
            where user_id = $1 and disabled_at is null and contributions_added_until < $2
            for update
            """,
            [user_id, today]
          )

        for account <- accounts do
          Repo.query!(
            """
            insert into transactions (
              account_id, user_id, name, date, amount, kind, investment_activity_label, category_id
            )
            select $1, $2, 'Paycheck contribution', payday, -$3::numeric, 'investment_contribution',
                   'Contribution',
                   (select id from categories
                    where user_id = $2 and name = 'Investment Contributions' limit 1)
            from unnest($4::date[]) as payday
            """,
            [
              account.id,
              user_id,
              account.paycheck_contribution,
              paydays(Date.add(account.added_until, 1), today)
            ]
          )

          Repo.query!("update accounts set contributions_added_until = $2 where id = $1", [
            account.id,
            today
          ])
        end

        {:ok, nil}
      end)

    :ok
  end

  @doc "The 15th and the last day of each month, or the Friday before when that's in a weekend."
  def paydays(from, to) do
    for date <- Date.range(from, to, 1),
        payday <- [%{date | day: 15}, Date.end_of_month(date)],
        date == Date.add(payday, -max(Date.day_of_week(payday) - 5, 0)),
        do: date
  end

  defp save_paycheck_contribution(account_id, amount, today) do
    Repo.query!(
      """
      update accounts
      set paycheck_contribution = $2::numeric,
          contributions_added_until = case when $2::numeric is not null then $3::date end
      where id = $1
      """,
      [account_id, amount, today]
    )
  end

  defp parse(params, subtype) do
    with {:ok, balance} <- TransactionEditing.parse_amount(params["balance"]),
         {:ok, contribution} <- parse_contribution(params["paycheck_contribution"], subtype) do
      case String.trim(params["name"] || "") do
        "" ->
          {:error, "Enter a name."}

        name ->
          institution_name = String.trim(params["institution_name"] || "")

          {:ok,
           %{
             name: name,
             institution_name: if(institution_name != "", do: institution_name),
             balance: balance,
             paycheck_contribution: contribution
           }}
      end
    end
  end

  defp parse_contribution(text, subtype) do
    if text in [nil, ""] or not paid_from_paycheck?(subtype) do
      {:ok, nil}
    else
      with {:ok, amount} <- TransactionEditing.parse_amount(text) do
        if Decimal.positive?(amount),
          do: {:ok, amount},
          else: {:error, "Enter a contribution above zero, or leave it empty."}
      end
    end
  end
end
