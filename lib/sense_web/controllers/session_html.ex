defmodule SenseWeb.SessionHTML do
  use SenseWeb, :html

  def new(assigns) do
    ~H"""
    <main class="mx-auto mt-32 w-72">
      <h1 class="mb-4 text-2xl font-medium">Sense</h1>
      <p :if={@error} role="alert" class="mb-3 text-negative">{@error}</p>
      <form action={~p"/sign-in"} method="post" class="space-y-3">
        <input type="hidden" name="_csrf_token" value={get_csrf_token()} />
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
          <span class="text-muted">Password</span>
          <input
            type="password"
            name="password"
            required
            autocomplete="current-password"
            class="field w-full"
          />
        </label>
        <button class="button-primary w-full py-1.5">Sign in</button>
      </form>
      <p :if={Sense.Mailer.from_address()} class="mt-4">
        <a href={~p"/forgot-password"} class="accent-link">Forgot your password?</a>
      </p>
      <p :if={Sense.Invites.signups_allowed?()} class="mt-4 text-muted">
        New here? <a href={~p"/sign-up"} class="accent-link">Create an account</a>
      </p>
    </main>
    """
  end
end
