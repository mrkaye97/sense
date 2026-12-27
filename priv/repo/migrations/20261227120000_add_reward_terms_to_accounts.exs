defmodule Sense.Repo.Migrations.AddRewardTermsToAccounts do
  use Ecto.Migration

  def change do
    alter table(:accounts) do
      add :reward_terms, :map
    end
  end
end
