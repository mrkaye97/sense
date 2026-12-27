defmodule Sense.Repo.Migrations.LinkRepaymentsToPurchases do
  use Ecto.Migration

  def change do
    alter table(:transactions) do
      add :repaid_purchase_id, references(:transactions, type: :uuid, on_delete: :nilify_all)
    end

    create index(:transactions, [:repaid_purchase_id], where: "repaid_purchase_id is not null")
  end
end
