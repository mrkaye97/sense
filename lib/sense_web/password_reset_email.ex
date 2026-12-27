defmodule SenseWeb.PasswordResetEmail do
  use SenseWeb, :html

  use Oban.Worker,
    queue: :email,
    max_attempts: 3,
    unique: [period: 2 * 60, fields: [:worker, :args]]

  alias Sense.{Mailer, SignIn}
  alias SenseWeb.ApiToken

  @doc """
  Also adds a job when nobody has this email, so the response time doesn't reveal
  whether the email exists.
  """
  def send_later(email) do
    {:ok, _} = %{user_id: SignIn.user_id_with_email(email)} |> __MODULE__.new() |> Oban.insert()
    :ok
  end

  @impl Oban.Worker
  def perform(%{args: %{"user_id" => nil}}), do: :ok

  def perform(%{args: %{"user_id" => user_id}}) do
    user = SignIn.user(user_id)
    link = url(~p"/reset-password?#{%{token: ApiToken.create(:password_reset, user)}}")
    Mailer.deliver_html(user.email, "Reset your Sense password", content(%{link: link}))
  end

  attr :link, :string, required: true

  defp content(assigns) do
    ~H"""
    <div style="max-width: 34rem; font: 16px/1.5 sans-serif; color: #1c2b2e">
      <p>Someone asked to reset the password of your Sense account.</p>
      <p><a href={@link} style="color: #3f6b2f">Choose a new password</a></p>
      <p style="color: #5b6b6e">
        The link works once, for an hour. If this wasn't you, ignore this email and your password stays the same.
      </p>
    </div>
    """
  end
end
