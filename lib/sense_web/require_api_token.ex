defmodule SenseWeb.RequireApiToken do
  import Plug.Conn

  def init(options), do: options

  def call(conn, _options) do
    with ["Bearer " <> token] <- get_req_header(conn, "authorization"),
         %{id: user_id} <- SenseWeb.ApiToken.user(:access, token) do
      assign(conn, :user_id, user_id)
    else
      _ ->
        conn
        |> put_status(:unauthorized)
        |> Phoenix.Controller.json(%{error: "unauthorized"})
        |> halt()
    end
  end
end
