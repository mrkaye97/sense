defmodule Sense.Mailer do
  use Swoosh.Mailer, otp_app: :sense

  @doc "The address emails come from, or nil when the server can't send any."
  def from_address, do: Application.get_env(:sense, :email_from)
end
