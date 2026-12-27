defmodule SenseWeb.SettingsLive do
  use SenseWeb, :live_view

  alias Sense.{Invites, Mailer, SignIn, WeeklySummary}
  alias SenseWeb.WeeklyEmail

  def mount(_params, _session, socket) do
    user_id = socket.assigns.user_id

    {:ok,
     assign(socket,
       page_title: "Settings",
       email: SignIn.user(user_id).email,
       can_send_email: Mailer.from_address() != nil,
       weekly_email: WeeklySummary.enabled?(user_id),
       message: nil,
       error: nil
     )}
  end

  def handle_event("toggle_weekly_email", _params, socket) do
    enabled = not socket.assigns.weekly_email
    WeeklySummary.set_enabled(socket.assigns.user_id, enabled)
    {:noreply, assign(socket, weekly_email: enabled)}
  end

  def handle_event("send_now", _params, socket) do
    case WeeklyEmail.send_to(socket.assigns.user_id) do
      :ok ->
        {:noreply, assign(socket, message: "Sent to #{socket.assigns.email}.", error: nil)}

      {:error, reason} ->
        {:noreply,
         assign(socket, message: nil, error: "The email wasn't sent: #{inspect(reason)}")}
    end
  end

  def render(assigns) do
    ~H"""
    <Layouts.app current_page={:settings}>
      <div class="max-w-2xl">
        <.page_header title="Settings" />
        <div class="space-y-9">
          <.section title="Weekly email">
            <p class="text-muted">
              Every Monday morning: what you spent, charges worth checking, transactions to review, banks that stopped syncing, and anything maturing in the next 30 days.
            </p>
            <p :if={not @can_send_email} class="mt-3">
              This server isn't set up to send email yet. The README says which settings it needs.
            </p>
            <div :if={@can_send_email} class="mt-3 flex flex-wrap items-center gap-x-5 gap-y-2">
              <label class="flex items-center gap-1.5">
                <input
                  type="checkbox"
                  id="weekly-email"
                  checked={@weekly_email}
                  phx-click="toggle_weekly_email"
                /> Send it to {@email}
              </label>
              <button type="button" phx-click="send_now" phx-disable-with="Sending…" class="button">
                Send one now
              </button>
              <p :if={@message} role="status" class="text-positive">{@message}</p>
            </div>
            <div :if={@error} class="mt-3"><.error_message message={@error} /></div>
          </.section>
          <.section title="Password">
            <p class="text-muted">
              Changing it signs you out in other browsers and in the Sure app.
            </p>
            <form action={~p"/settings/password"} method="post" class="mt-3 max-w-72 space-y-3">
              <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
              <input type="email" value={@email} autocomplete="username" readonly hidden />
              <label class="block">
                <span class="text-muted">Current password</span>
                <input
                  type="password"
                  name="current_password"
                  required
                  autocomplete="current-password"
                  class="field w-full"
                />
              </label>
              <label class="block">
                <span class="text-muted">
                  New password (at least {Invites.minimum_password_length()} characters)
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
              <button class="button">Change password</button>
            </form>
            <p :if={message = @flash["password_changed"]} role="status" class="mt-3 text-positive">
              {message}
            </p>
            <div :if={message = @flash["password_error"]} class="mt-3">
              <.error_message message={message} />
            </div>
          </.section>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
