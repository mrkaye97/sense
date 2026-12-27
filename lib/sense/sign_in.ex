defmodule Sense.SignIn do
  alias Sense.{Invites, Repo}

  @doc "Returns the user with this email and password, or nil."
  def user_with_email_and_password(email, password) do
    case Repo.rows!(
           "select id, email, password_digest, password_version from users where email = $1",
           [normalize_email(email)]
         ) do
      [user] ->
        if Bcrypt.verify_pass(password, user.password_digest), do: user

      [] ->
        # Takes as long as checking a real password, so the response time
        # doesn't reveal whether the email exists.
        Bcrypt.no_user_verify()
        nil
    end
  end

  def user(id) do
    """
    select id, email, password_digest, password_version, timezone, created_at, updated_at
    from users
    where id = $1
    """
    |> Repo.rows!([id])
    |> List.first()
  end

  def user_id_with_email(email) do
    case Repo.rows!("select id from users where email = $1", [normalize_email(email)]) do
      [user] -> user.id
      [] -> nil
    end
  end

  @doc "The signed-in user, or nil when they signed in before the password last changed."
  def user_in_session(session) do
    with user_id when user_id != nil <- session["user_id"],
         %{password_version: version} = user <- user(user_id),
         # Sessions from before versions existed don't have one.
         ^version <- Map.get(session, "password_version", 0) do
      user
    else
      _ -> nil
    end
  end

  @doc "Signs the user out everywhere, because sessions and app tokens depend on the password."
  def change_password(user_id, password) do
    with {:ok, password_digest} <- hash_password(password) do
      [user] =
        Repo.rows!(
          """
          update users
          set password_digest = $2, password_version = password_version + 1, updated_at = now()
          where id = $1
          returning id, password_version
          """,
          [user_id, password_digest]
        )

      {:ok, user}
    end
  end

  def hash_password(password) do
    if String.length(password) < Invites.minimum_password_length(),
      do:
        {:error,
         "Choose a password with at least #{Invites.minimum_password_length()} characters."},
      else: {:ok, Bcrypt.hash_pwd_salt(password)}
  end

  def normalize_email(email), do: email |> String.trim() |> String.downcase()

  def list_user_ids do
    for user <- Repo.rows!("select id from users order by created_at"), do: user.id
  end
end
