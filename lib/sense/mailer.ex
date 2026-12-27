defmodule Sense.Mailer do
  use Swoosh.Mailer, otp_app: :sense

  @doc "The address emails come from, or nil when the server can't send any."
  def from_address, do: Application.get_env(:sense, :email_from)

  def deliver_html(to, subject, content) do
    html = content |> Phoenix.HTML.Safe.to_iodata() |> IO.iodata_to_binary()

    with {:ok, _} <-
           Swoosh.Email.new(from: {"Sense", from_address()}, to: to, subject: subject)
           |> Swoosh.Email.html_body(html)
           |> deliver(),
         do: :ok
  end
end
