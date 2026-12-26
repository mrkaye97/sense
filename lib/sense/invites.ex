defmodule Sense.Invites do
  @moduledoc "Links that each let one new person make an account."

  alias Sense.{Categories, Repo, Rules}

  @days_valid 7
  @minimum_password_length 12

  def days_valid, do: @days_valid
  def minimum_password_length, do: @minimum_password_length

  @doc "Returns the id that goes in the link."
  def create(user_id) do
    [%{id: id}] =
      Repo.rows!("insert into invites (invited_by) values ($1::text::uuid) returning id::text", [
        user_id
      ])

    id
  end

  def valid?(id) do
    Repo.rows!("select 1 as found from invites where id::text = $1 and #{still_valid_sql()}", [id]) !=
      []
  end

  @doc """
  Makes an account and uses up the invite. The new person starts in the time zone
  of whoever invited them.
  """
  def accept(id, email, password) do
    email = email |> String.trim() |> String.downcase()

    cond do
      not String.match?(email, ~r/\A[^\s@]+@[^\s@]+\z/) ->
        {:error, "Enter an email address."}

      String.length(password) < @minimum_password_length ->
        {:error, "Choose a password with at least #{@minimum_password_length} characters."}

      true ->
        password_digest = Bcrypt.hash_pwd_salt(password)

        Repo.transact(fn ->
          with {:ok, timezone} <- use_up(id),
               {:ok, user} <- insert_user(email, password_digest, timezone) do
            Categories.create_starting_categories(user.id)
            Rules.create_built_in_rules(user.id)
            {:ok, user}
          end
        end)
    end
  end

  defp use_up(id) do
    case Repo.rows!(
           """
           delete from invites
           using users
           where users.id = invites.invited_by and invites.id::text = $1 and #{still_valid_sql()}
           returning users.timezone
           """,
           [id]
         ) do
      [%{timezone: timezone}] -> {:ok, timezone}
      [] -> {:error, "This invite link was already used or is too old."}
    end
  end

  defp insert_user(email, password_digest, timezone) do
    case Repo.rows!(
           """
           insert into users (email, password_digest, timezone)
           select $1, $2, $3
           where not exists (select 1 from users where lower(email) = $1)
           on conflict (email) do nothing
           returning id::text
           """,
           [email, password_digest, timezone]
         ) do
      [user] -> {:ok, user}
      [] -> {:error, "There is already an account with this email."}
    end
  end

  defp still_valid_sql, do: "invites.created_at > now() - interval '#{@days_valid} days'"
end
