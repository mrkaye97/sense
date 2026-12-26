defmodule SenseWeb.SignUpController do
  use SenseWeb, :controller

  alias Sense.Invites
  alias SenseWeb.SessionController

  def new(conn, %{"invite_id" => id}) do
    if Invites.valid?(id) do
      render(conn, :new, invite_id: id, email: "", error: nil)
    else
      conn |> put_status(:not_found) |> render(:invalid_invite)
    end
  end

  def create(conn, %{"invite_id" => id, "email" => email, "password" => password}) do
    case Invites.accept(id, email, password) do
      {:ok, user} ->
        SessionController.start_session(conn, user)

      {:error, message} ->
        conn
        |> put_status(:unprocessable_entity)
        |> render(:new, invite_id: id, email: email, error: message)
    end
  end
end
