defmodule SenseWeb.ErrorJSON do
  # The Sure app looks for "not_found" to tell that a transaction is already deleted.
  def render("404.json", _assigns), do: %{error: "not_found"}

  def render(template, _assigns),
    do: %{error: Phoenix.Controller.status_message_from_template(template)}
end
