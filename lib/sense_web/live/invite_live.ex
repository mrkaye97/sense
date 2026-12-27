defmodule SenseWeb.InviteLive do
  use SenseWeb, :live_view

  alias Sense.Invites

  def mount(_params, _session, socket) do
    {:ok, assign(socket, page_title: "Invite", link: nil)}
  end

  def handle_event("create", _params, socket) do
    id = Invites.create(socket.assigns.user_id)
    {:noreply, assign(socket, link: url(~p"/sign-up/#{id}"))}
  end

  def render(assigns) do
    ~H"""
    <Layouts.app current_page={:invite}>
      <div class="max-w-2xl">
        <.page_header title="Invite someone">
          <:actions>
            <button type="button" phx-click="create" class="button">Create link</button>
          </:actions>
        </.page_header>
        <p class="text-muted">
          Each link makes one account, and works for {Invites.days_valid()} days. The new person has their own banks, transactions and budgets. Neither of you can see the other's.
        </p>
        <div :if={@link} id="invite-link" phx-hook=".CopyLink" class="mt-4 flex gap-2">
          <input value={@link} readonly aria-label="Invite link" class="field min-w-0 flex-1" />
          <button type="button" class="button w-20">Copy</button>
        </div>
        <script :type={Phoenix.LiveView.ColocatedHook} name=".CopyLink">
          export default {
            mounted() {
              const input = this.el.querySelector("input")
              const button = this.el.querySelector("button")
              button.addEventListener("click", async () => {
                input.select()
                await navigator.clipboard.writeText(input.value)
                button.textContent = "Copied"
                setTimeout(() => button.textContent = "Copy", 2000)
              })
            }
          }
        </script>
      </div>
    </Layouts.app>
    """
  end
end
