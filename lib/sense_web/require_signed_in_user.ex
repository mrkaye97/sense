defmodule SenseWeb.RequireSignedInUser do
  import Phoenix.Component, only: [assign: 2]
  import Phoenix.LiveView

  def on_mount(:default, _params, session, socket) do
    user_id = session["user_id"]

    if user_id && Sense.SignIn.user(user_id) do
      {:cont, assign(socket, user_id: user_id)}
    else
      {:halt, redirect(socket, to: "/sign-in")}
    end
  end
end
