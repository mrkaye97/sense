defmodule SenseWeb.SignUpController do
  use SenseWeb, :controller

  alias Sense.Invites
  alias SenseWeb.SessionController

  plug :put_page_title

  defp put_page_title(conn, _options), do: assign(conn, :page_title, "Create an account")

  def new(conn, %{"invite_id" => id}) do
    if Invites.valid?(id) do
      render(conn, :new, action: ~p"/sign-up/#{id}", email: "", error: nil)
    else
      conn |> put_status(:not_found) |> render(:invalid_invite)
    end
  end

  def new(conn, _params) do
    if Invites.signups_allowed?(),
      do: render(conn, :new, action: ~p"/sign-up", email: "", error: nil),
      else: redirect(conn, to: ~p"/sign-in")
  end

  def create(conn, %{"invite_id" => id, "email" => email, "password" => password}) do
    respond(conn, Invites.accept(id, email, password), ~p"/sign-up/#{id}", email)
  end

  def create(conn, %{"email" => email, "password" => password} = params) do
    result = Invites.sign_up_without_invite(email, password, params["timezone"])
    respond(conn, result, ~p"/sign-up", email)
  end

  defp respond(conn, {:ok, user}, _action, _email),
    do: SessionController.start_session(conn, user)

  defp respond(conn, {:error, message}, action, email) do
    conn
    |> put_status(:unprocessable_entity)
    |> render(:new, action: action, email: email, error: message)
  end
end
