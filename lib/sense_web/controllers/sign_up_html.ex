defmodule SenseWeb.SignUpHTML do
  use SenseWeb, :html

  alias Sense.Invites

  def new(assigns) do
    ~H"""
    <main class="mx-auto mt-32 w-72">
      <h1 class="mb-4 text-2xl font-medium">Create your account</h1>
      <p :if={@error} role="alert" class="mb-3 text-negative">{@error}</p>
      <form action={@action} method="post" class="space-y-3">
        <input type="hidden" name="_csrf_token" value={get_csrf_token()} />
        <input type="hidden" name="timezone" />
        <label class="block">
          <span class="text-muted">Email</span>
          <input
            type="email"
            name="email"
            value={@email}
            required
            autofocus
            autocomplete="username"
            class="field w-full"
          />
        </label>
        <label class="block">
          <span class="text-muted">
            Password (at least {Invites.minimum_password_length()} characters)
          </span>
          <input
            type="password"
            name="password"
            required
            minlength={Invites.minimum_password_length()}
            autocomplete="new-password"
            class="field w-full"
          />
        </label>
        <button class="button-primary w-full py-1.5">Create account</button>
      </form>
      <p class="mt-4 text-muted">
        Already have an account? <a href={~p"/sign-in"} class="accent-link">Sign in</a>
      </p>
    </main>
    """
  end

  def invalid_invite(assigns) do
    ~H"""
    <main class="mx-auto mt-32 w-72">
      <h1 class="mb-4 text-2xl font-medium">This invite link doesn't work</h1>
      <p class="text-muted">It was already used or is too old. Ask for a new one.</p>
      <p class="mt-4"><a href={~p"/sign-in"} class="accent-link">Back to sign in</a></p>
    </main>
    """
  end
end
