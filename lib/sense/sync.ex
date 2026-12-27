defmodule Sense.Sync do
  @moduledoc """
  Gets new transactions, holdings and prices, then recalculates what depends on
  them. Runs on a schedule and when someone asks for it.
  """

  use Oban.Worker,
    queue: :sync,
    max_attempts: 1,
    unique: [period: :infinity, states: [:available, :scheduled, :executing]]

  alias Sense.{
    AccountHistory,
    Banks,
    ManualAccounts,
    MarketPrices,
    Repo,
    Rules,
    SignIn,
    Today,
    Transfers
  }

  require Logger

  @seconds_banks_need 300

  @doc """
  Only one app may sync with Plaid at a time, because each app keeps its own
  position in the bank's list of changes. That's why syncing is off by default.
  """
  def enabled?, do: Application.get_env(:sense, :sync_enabled, false)

  @doc """
  Syncs now, and again a few minutes later with whatever the banks answered in the
  meantime.
  """
  def start, do: %{ask_banks: true} |> new() |> Oban.insert()

  @doc "Whether a sync is running or waiting, and when the last one started."
  def status do
    [status] =
      Repo.rows!("""
      select coalesce(bool_or(state in ('available', 'executing')), false) as running,
             max(attempted_at) filter (where state in ('completed', 'discarded')) at time zone 'UTC' as last_started_at
      from oban_jobs
      where worker = 'Sense.Sync'
      """)

    status
  end

  @impl true
  def perform(%{args: args}) do
    if enabled?() do
      if args["ask_banks"] do
        ask_banks_for_new_transactions()
        {:ok, _} = %{} |> new(schedule_in: @seconds_banks_need) |> Oban.insert()
      end

      case run() do
        [] -> :ok
        failures -> {:error, failures}
      end
    else
      {:cancel, "Syncing is turned off"}
    end
  end

  @impl true
  def timeout(_job), do: :timer.minutes(15)

  @doc "Returns the banks that failed, with the reason. The others are saved."
  def run do
    users = for id <- SignIn.list_user_ids(), do: %{id: id, today: Today.date(id)}

    failures =
      for user <- users,
          bank <- Banks.list(user.id),
          {:error, reason} <- [sync_bank(bank, user.today)] do
        Logger.error("Could not sync #{bank.name}: #{reason}")
        {bank.name, reason}
      end

    if users != [], do: users |> Enum.map(& &1.today) |> Enum.max(Date) |> MarketPrices.update()

    Enum.each(users, &ManualAccounts.add_paycheck_contributions(&1.id, &1.today))
    Enum.each(users, &AccountHistory.bring_all_up_to_date(&1.id, &1.today))
    {:ok, _} = Transfers.link_matching()
    Enum.each(users, &Rules.run_on_changed_transactions(&1.id))
    failures
  end

  defp ask_banks_for_new_transactions do
    for user_id <- SignIn.list_user_ids(),
        bank <- Banks.list(user_id),
        {:error, reason} <- [Banks.request_new_transactions(bank.id)] do
      Logger.warning("Could not ask #{bank.name} for new transactions: #{reason}")
    end
  end

  # An unexpected answer from one bank must not stop the others.
  defp sync_bank(bank, today) do
    Banks.sync(bank.id, today)
  rescue
    error -> {:error, Exception.format(:error, error, __STACKTRACE__)}
  end
end
