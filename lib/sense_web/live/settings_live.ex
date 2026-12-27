defmodule SenseWeb.SettingsLive do
  use SenseWeb, :live_view

  alias Sense.{Mailer, SignIn, WeeklySummary}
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
      </div>
    </Layouts.app>
    """
  end
end
