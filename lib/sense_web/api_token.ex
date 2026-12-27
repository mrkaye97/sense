defmodule SenseWeb.ApiToken do
  @moduledoc """
  Tokens for the Sure app and for links that reset a password. They aren't stored. Each contains the user's password
  digest, encrypted, so changing the password makes all of them stop working.
  """

  alias Sense.SignIn
  alias SenseWeb.Endpoint

  @seconds_valid %{
    access: 30 * 24 * 60 * 60,
    refresh: 365 * 24 * 60 * 60,
    password_reset: 60 * 60
  }

  @doc "The fields that the app reads after signing in or refreshing."
  def create_pair(user) do
    %{
      access_token: create(:access, user),
      refresh_token: create(:refresh, user),
      token_type: "Bearer",
      expires_in: @seconds_valid.access,
      created_at: System.system_time(:second)
    }
  end

  @doc "The user a token of this kind belongs to, or nil."
  def user(kind, token) do
    with {:ok, {user_id, password_digest}} <-
           Phoenix.Token.decrypt(Endpoint, secret(kind), token, max_age: @seconds_valid[kind]),
         %{password_digest: ^password_digest} = user <- SignIn.user(user_id) do
      user
    else
      _ -> nil
    end
  end

  def create(kind, user),
    do: Phoenix.Token.encrypt(Endpoint, secret(kind), {user.id, user.password_digest})

  defp secret(kind), do: "api #{kind} token"
end
