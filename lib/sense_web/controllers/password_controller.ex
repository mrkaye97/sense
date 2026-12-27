defmodule SenseWeb.PasswordController do
  use SenseWeb, :controller

  alias Sense.{Mailer, SignIn}
  alias SenseWeb.{ApiToken, PasswordResetEmail, SessionController}

  plug :put_page_title
  plug :require_email_server when action in [:forgot, :send_link]

  defp put_page_title(conn, _options), do: assign(conn, :page_title, "Reset your password")

  defp require_email_server(conn, _options) do
    if Mailer.from_address(),
      do: conn,
      else: conn |> redirect(to: ~p"/sign-in") |> halt()
  end

  def forgot(conn, _params), do: render(conn, :forgot)

  def send_link(conn, %{"email" => email}) do
    PasswordResetEmail.send_later(email)
    render(conn, :link_sent)
  end

  def choose(conn, params) do
    token = params["token"] || ""

    if ApiToken.user(:password_reset, token),
      do: render(conn, :choose, token: token, error: nil),
      else: invalid_link(conn)
  end

  def reset(conn, %{"token" => token, "password" => password}) do
    with %{} = user <- ApiToken.user(:password_reset, token),
         {:ok, user} <- SignIn.change_password(user.id, password) do
      SessionController.disconnect_open_pages(user.id)
      SessionController.start_session(conn, user)
    else
      nil ->
        invalid_link(conn)

      {:error, message} ->
        conn
        |> put_status(:unprocessable_entity)
        |> render(:choose, token: token, error: message)
    end
  end

  def change(conn, %{"current_password" => current_password, "password" => password}) do
    case SignIn.user_in_session(get_session(conn)) do
      nil ->
        redirect(conn, to: ~p"/sign-in")

      user ->
        with %{} <- SignIn.user_with_email_and_password(user.email, current_password),
             {:ok, user} <- SignIn.change_password(user.id, password) do
          SessionController.disconnect_open_pages(user.id)

          conn
          |> put_flash(:password_changed, "Password changed.")
          |> SessionController.start_session(user, ~p"/settings")
        else
          nil -> back_to_settings(conn, "The current password is wrong.")
          {:error, message} -> back_to_settings(conn, message)
        end
    end
  end

  defp back_to_settings(conn, error),
    do: conn |> put_flash(:password_error, error) |> redirect(to: ~p"/settings")

  defp invalid_link(conn), do: conn |> put_status(:not_found) |> render(:invalid_link)
end
