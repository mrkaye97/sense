defmodule SenseWeb.HealthController do
  use SenseWeb, :controller

  def show(conn, _params) do
    Sense.Repo.query!("select 1")
    text(conn, "OK")
  end
end
