defmodule Sense.Banks do
  @moduledoc "Bank connections at Plaid, and the Plaid keys each person makes them with."

  alias Sense.{BankImport, Plaid, Repo, TokenEncryption}

  def list(user_id) do
    Repo.rows!(
      """
      select id, name, status, updated_at
      from plaid_items
      where user_id = $1
      order by name
      """,
      [user_id]
    )
  end

  def has_plaid_keys?(user_id),
    do: Repo.rows!("select 1 as found from plaid_keys where user_id = $1", [user_id]) != []

  @doc """
  Saves the keys if Plaid accepts them. When the person already has banks, the keys must
  also work for those, because Plaid ties a bank to the account it was connected with.
  """
  def save_plaid_keys(user_id, client_id, secret) do
    keys = %{client_id: String.trim(client_id), secret: String.trim(secret)}

    with {:ok, _} <- Plaid.create_link_token(with_any_bank(keys, user_id), user_id) do
      Repo.query!(
        """
        insert into plaid_keys (user_id, encrypted_client_id, encrypted_secret)
        values ($1, $2, $3)
        on conflict (user_id) do update
        set encrypted_client_id = excluded.encrypted_client_id,
            encrypted_secret = excluded.encrypted_secret
        """,
        [user_id, TokenEncryption.encrypt(keys.client_id), TokenEncryption.encrypt(keys.secret)]
      )

      :ok
    end
  end

  defp with_any_bank(keys, user_id) do
    case Repo.rows!("select access_token from plaid_items where user_id = $1 limit 1", [user_id]) do
      [bank] -> Map.put(keys, :access_token, TokenEncryption.decrypt(bank.access_token))
      [] -> keys
    end
  end

  def request_new_transactions(bank_id) do
    with {:ok, bank} <- connection(bank_id), do: Plaid.request_new_transactions(bank)
  end

  @doc "Gets the changes since the last sync and saves them."
  def sync(bank_id, today) do
    with {:ok, bank} <- connection(bank_id),
         {:ok, fetched} <-
           Plaid.fetch(bank, bank.next_cursor, bank.investments_updated_at, today),
         {:ok, _} <- BankImport.store(bank_id, bank.next_cursor, fetched, today) do
      :ok
    else
      {:error, "ITEM_LOGIN_REQUIRED" = code} ->
        Repo.query!(
          "update plaid_items set status = 'requires_update' where id = $1",
          [
            bank_id
          ]
        )

        {:error, code}

      {:error, reason} ->
        {:error, reason}
    end
  end

  def link_token_to_add(user_id) do
    with {:ok, keys} <- plaid_keys(user_id), do: Plaid.create_link_token(keys, user_id)
  end

  def link_token_to_reconnect(user_id, bank_id) do
    with {:ok, bank} <- connection(bank_id), do: Plaid.create_link_token(bank, user_id)
  end

  def add(user_id, public_token, name) do
    with {:ok, keys} <- plaid_keys(user_id),
         {:ok, %{access_token: access_token, plaid_id: plaid_id}} <-
           Plaid.exchange_public_token(keys, public_token) do
      Repo.query!(
        """
        insert into plaid_items (user_id, name, plaid_id, access_token)
        values ($1, $2, $3, $4)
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
      "update plaid_items set status = 'good', investments_updated_at = null where id = $1",
      [bank_id]
    )
  end

  defp connection(bank_id) do
    [bank] =
      Repo.rows!(
        """
        select user_id, access_token, next_cursor, investments_updated_at
        from plaid_items
        where id = $1
        """,
        [bank_id]
      )

    with {:ok, keys} <- plaid_keys(bank.user_id) do
      {:ok, Map.merge(%{bank | access_token: TokenEncryption.decrypt(bank.access_token)}, keys)}
    end
  end

  defp plaid_keys(user_id) do
    case Repo.rows!(
           "select encrypted_client_id, encrypted_secret from plaid_keys where user_id = $1",
           [user_id]
         ) do
      [keys] ->
        {:ok,
         %{
           client_id: TokenEncryption.decrypt(keys.encrypted_client_id),
           secret: TokenEncryption.decrypt(keys.encrypted_secret)
         }}

      [] ->
        {:error, "There are no Plaid keys yet."}
    end
  end
end
