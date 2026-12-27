defmodule Sense.Invites do
  @moduledoc "Makes accounts, either from a link that works for one person or without one."

  alias Sense.{Categories, Repo}

  @days_valid 7
  @minimum_password_length 12
  @default_timezone "America/New_York"

  def days_valid, do: @days_valid
  def minimum_password_length, do: @minimum_password_length

  @doc "Whether people can make an account without an invite."
  def signups_allowed?, do: Application.fetch_env!(:sense, :signups_allowed)

  @doc "Returns the id that goes in the link."
  def create(user_id) do
    [%{id: id}] =
      Repo.rows!("insert into invites (invited_by) values ($1) returning id", [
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
  def accept(id, email, password), do: create_account(email, password, fn -> use_up(id) end)

  def sign_up_without_invite(email, password, timezone) do
    if signups_allowed?(),
      do: create_account(email, password, fn -> {:ok, known_timezone(timezone)} end),
      else: {:error, "You need an invite to make an account."}
  end

  defp create_account(email, password, get_timezone) do
    email = email |> String.trim() |> String.downcase()

    cond do
      not String.match?(email, ~r/\A[^\s@]+@[^\s@]+\z/) ->
        {:error, "Enter an email address."}

      String.length(password) < @minimum_password_length ->
        {:error, "Choose a password with at least #{@minimum_password_length} characters."}

      true ->
        password_digest = Bcrypt.hash_pwd_salt(password)

        Repo.transact(fn ->
          with {:ok, timezone} <- get_timezone.(),
               {:ok, user} <- insert_user(email, password_digest, timezone) do
            Categories.create_starting_categories(user.id)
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

  defp known_timezone(timezone) do
    case Repo.rows!("select name from pg_timezone_names where name = $1", [timezone]) do
      [%{name: name}] -> name
      [] -> @default_timezone
    end
  end

  defp insert_user(email, password_digest, timezone) do
    case Repo.rows!(
           """
           insert into users (email, password_digest, timezone)
           values ($1, $2, $3)
           on conflict (email) do nothing
           returning id
           """,
           [email, password_digest, timezone]
         ) do
      [user] -> {:ok, user}
      [] -> {:error, "There is already an account with this email."}
    end
  end

  defp still_valid_sql, do: "invites.created_at > now() - interval '#{@days_valid} days'"
end
