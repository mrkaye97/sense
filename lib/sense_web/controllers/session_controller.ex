defmodule SenseWeb.SessionController do
  use SenseWeb, :controller

  def new(conn, _params), do: render(conn, :new, page_title: "Sign in", email: "", error: nil)

  def create(conn, %{"email" => email, "password" => password}) do
    case Sense.SignIn.user_with_email_and_password(email, password) do
      nil ->
        conn
        |> put_status(:unprocessable_entity)
        |> render(:new, page_title: "Sign in", email: email, error: "Invalid email or password.")

      user ->
        start_session(conn, user)
    end
  end

  def start_session(conn, user) do
    conn
    |> configure_session(renew: true)
    |> clear_session()
    |> put_session(:user_id, user.id)
    |> put_session(:live_socket_id, live_socket_id(user.id))
    |> redirect(to: ~p"/")
  end

  @doc "The Sure app opens Sure's sign-in address to check that a server is there."
  def redirect_from_sure_address(conn, _params), do: redirect(conn, to: ~p"/sign-in")

  def delete(conn, _params) do
    if user_id = get_session(conn, :user_id) do
      SenseWeb.Endpoint.broadcast(live_socket_id(user_id), "disconnect", %{})
    end

    conn
    |> configure_session(drop: true)
    |> redirect(to: ~p"/sign-in")
  end

  defp live_socket_id(user_id), do: "user:#{user_id}"
end
