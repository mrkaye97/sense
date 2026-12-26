defmodule Sense.Banks do
  @moduledoc "Bank connections at Plaid."

  alias Sense.{BankImport, Plaid, Repo, TokenEncryption}

  def list(user_id) do
    Repo.rows!(
      """
      select id::text, name, status, updated_at
      from plaid_items
      where user_id = $1::text::uuid
      order by name
      """,
      [user_id]
    )
  end

  def request_new_transactions(bank_id) do
    Plaid.request_new_transactions(credentials(bank_id).access_token)
  end

  @doc "Gets the changes since the last sync and saves them."
  def sync(bank_id, today) do
    bank = credentials(bank_id)
    cursor = bank.next_cursor

    with {:ok, fetched} <-
           Plaid.fetch(bank.access_token, cursor, bank.investments_updated_at, today),
         {:ok, _} <- BankImport.store(bank_id, cursor, fetched, today) do
      :ok
    else
      {:error, "ITEM_LOGIN_REQUIRED" = code} ->
        Repo.query!(
          "update plaid_items set status = 'requires_update' where id = $1::text::uuid",
          [
            bank_id
          ]
        )

        {:error, code}

      {:error, reason} ->
        {:error, reason}
    end
  end

  def link_token_to_add(user_id), do: Plaid.create_link_token(user_id)

  def link_token_to_reconnect(user_id, bank_id) do
    Plaid.create_link_token(user_id, credentials(bank_id).access_token)
  end

  def add(user_id, public_token, name) do
    with {:ok, %{access_token: access_token, plaid_id: plaid_id}} <-
           Plaid.exchange_public_token(public_token) do
      Repo.query!(
        """
        insert into plaid_items (user_id, name, plaid_id, access_token, created_at, updated_at)
        values ($1::text::uuid, $2, $3, $4, now(), now())
        """,
        [user_id, name, plaid_id, TokenEncryption.encrypt(access_token)]
      )

      :ok
    end
  end

  # Accounts can be added while reconnecting, so the next sync gets their investments
  # even when Plaid reports no newer update.
  def mark_as_reconnected(bank_id) do
    Repo.query!(
      "update plaid_items set status = 'good', investments_updated_at = null where id = $1::text::uuid",
      [bank_id]
    )
  end

  defp credentials(bank_id) do
    [bank] =
      Repo.rows!(
        "select access_token, next_cursor, investments_updated_at from plaid_items where id = $1::text::uuid",
        [bank_id]
      )

    %{bank | access_token: TokenEncryption.decrypt(bank.access_token)}
  end
end
