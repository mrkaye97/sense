defmodule SenseWeb.Api.AuthController do
  use SenseWeb, :controller

  alias Sense.SignIn
  alias SenseWeb.ApiToken

  def login(conn, %{"email" => email, "password" => password}) do
    case SignIn.user_with_email_and_password(email, password) do
      nil ->
        conn |> put_status(:unauthorized) |> json(%{error: "Invalid email or password."})

      user ->
        user_fields = %{id: user.id, email: user.email, ui_layout: "dashboard", ai_enabled: false}
        json(conn, user |> ApiToken.create_pair() |> Map.put(:user, user_fields))
    end
  end

  def refresh(conn, %{"refresh_token" => token}) do
    case ApiToken.user(:refresh, token) do
      nil -> conn |> put_status(:unauthorized) |> json(%{error: "Sign in again."})
      user -> json(conn, ApiToken.create_pair(user))
    end
  end

  def sso_providers(conn, _params), do: json(conn, %{providers: []})
end
