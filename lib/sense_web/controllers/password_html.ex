defmodule SenseWeb.PasswordHTML do
  use SenseWeb, :html

  alias Sense.{Invites, Mailer}

  def forgot(assigns) do
    ~H"""
    <main class="mx-auto mt-32 w-72">
      <h1 class="mb-4 text-2xl font-medium">Reset your password</h1>
      <form action={~p"/forgot-password"} method="post" class="space-y-3">
        <input type="hidden" name="_csrf_token" value={get_csrf_token()} />
        <label class="block">
          <span class="text-muted">Email</span>
          <input
            type="email"
            name="email"
            required
            autofocus
            autocomplete="username"
            class="field w-full"
          />
        </label>
        <button class="button-primary w-full py-1.5">Email me a link</button>
      </form>
      <p class="mt-4"><a href={~p"/sign-in"} class="accent-link">Back to sign in</a></p>
    </main>
    """
  end

  def link_sent(assigns) do
    ~H"""
    <main class="mx-auto mt-32 w-72">
      <h1 class="mb-4 text-2xl font-medium">Check your email</h1>
      <p class="text-muted">
        If there's an account with that address, a link to choose a new password is on its way. It works for an hour.
      </p>
      <p class="mt-4"><a href={~p"/sign-in"} class="accent-link">Back to sign in</a></p>
    </main>
    """
  end

  def choose(assigns) do
    ~H"""
    <main class="mx-auto mt-32 w-72">
      <h1 class="mb-4 text-2xl font-medium">Choose a new password</h1>
      <p :if={@error} role="alert" class="mb-3 text-negative">{@error}</p>
      <form action={~p"/reset-password"} method="post" class="space-y-3">
        <input type="hidden" name="_csrf_token" value={get_csrf_token()} />
        <input type="hidden" name="token" value={@token} />
        <label class="block">
          <span class="text-muted">
            New password (at least {Invites.minimum_password_length()} characters)
          </span>
          <input
            type="password"
            name="password"
            required
            autofocus
            minlength={Invites.minimum_password_length()}
            autocomplete="new-password"
            class="field w-full"
          />
        </label>
        <button class="button-primary w-full py-1.5">Save and sign in</button>
      </form>
    </main>
    """
  end

  def invalid_link(assigns) do
    ~H"""
    <main class="mx-auto mt-32 w-72">
      <h1 class="mb-4 text-2xl font-medium">This link doesn't work</h1>
      <p class="text-muted">It was already used or is too old.</p>
      <p :if={Mailer.from_address()} class="mt-4">
        <a href={~p"/forgot-password"} class="accent-link">Get a new one</a>
      </p>
      <p class="mt-4"><a href={~p"/sign-in"} class="accent-link">Back to sign in</a></p>
    </main>
    """
  end
end
