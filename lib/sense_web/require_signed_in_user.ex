defmodule SenseWeb.RequireSignedInUser do
  import Phoenix.Component, only: [assign: 2]
  import Phoenix.LiveView

  def on_mount(:default, _params, session, socket) do
    if user = Sense.SignIn.user_in_session(session) do
      {:cont, assign(socket, user_id: user.id)}
    else
      {:halt, redirect(socket, to: "/sign-in")}
    end
  end
end
