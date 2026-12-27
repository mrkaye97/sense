defmodule SenseWeb.AccountsLive do
  use SenseWeb, :live_view

  alias Sense.{Accounts, Banks, Sync}
  alias SenseWeb.ManualAccountModal

  @check_every_ms 2000

  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(
        page_title: "Accounts",
        error: nil,
        adding_by_hand: false,
        editing_plaid_keys: false
      )
      |> load()

    {:ok, socket}
  end

  def handle_event("sync", _params, socket) do
    {:ok, _} = Sync.start()
    {:noreply, load(socket)}
  end

  def handle_event("edit_plaid_keys", _params, socket) do
    {:noreply, assign(socket, editing_plaid_keys: true, plaid_keys_error: nil)}
  end

  def handle_event("close", _params, socket) do
    {:noreply, assign(socket, editing_plaid_keys: false)}
  end

  def handle_event("save_plaid_keys", %{"client_id" => client_id, "secret" => secret}, socket) do
    case Banks.save_plaid_keys(socket.assigns.user_id, client_id, secret) do
      :ok ->
        {:noreply, socket |> assign(editing_plaid_keys: false) |> load()}

      {:error, reason} ->
        {:noreply, assign(socket, plaid_keys_error: plaid_keys_error(reason))}
    end
  end

  def handle_event("add", _params, %{assigns: %{has_plaid_keys: false}} = socket),
    do: handle_event("edit_plaid_keys", %{}, socket)

  def handle_event("add", _params, socket) do
    {:noreply, open_plaid(socket, Banks.link_token_to_add(socket.assigns.user_id), nil)}
  end

  def handle_event("reconnect", %{"id" => id}, socket) do
    bank = find_bank(socket, id)
    token = Banks.link_token_to_reconnect(socket.assigns.user_id, bank.id)
    {:noreply, open_plaid(socket, token, bank.id)}
  end

  def handle_event("plaid_finished", %{"bank_id" => nil} = params, socket) do
    case Banks.add(socket.assigns.user_id, params["public_token"], params["name"]) do
      :ok ->
        handle_event("sync", %{}, socket)

      {:error, reason} ->
        {:noreply, assign(socket, error: "Couldn't add the institution: #{reason}")}
    end
  end

  def handle_event("plaid_finished", %{"bank_id" => bank_id}, socket) do
    bank = find_bank(socket, bank_id)
    Banks.mark_as_reconnected(bank.id)
    handle_event("sync", %{}, socket)
  end

  def handle_event("add_by_hand", _params, socket) do
    {:noreply, assign(socket, adding_by_hand: true)}
  end

  def handle_info({ManualAccountModal, :closed}, socket) do
    {:noreply, assign(socket, adding_by_hand: false)}
  end

  def handle_info({ManualAccountModal, {:saved, _id}}, socket) do
    {:noreply, socket |> assign(adding_by_hand: false) |> load()}
  end

  def handle_info(:check_status, socket), do: {:noreply, load(socket)}

  defp plaid_keys_error("INVALID_API_KEYS"),
    do: "Plaid doesn't recognize this client ID and secret. Use the production secret."

  defp plaid_keys_error("INVALID_ACCESS_TOKEN"),
    do: "Your banks were connected with another Plaid account. Use the keys from that one."

  defp plaid_keys_error(reason), do: "Plaid didn't accept these keys: #{reason}"

  defp find_bank(socket, id), do: %{} = Enum.find(socket.assigns.banks, &(&1.id == id))

  defp open_plaid(socket, {:ok, token}, bank_id) do
    socket |> assign(error: nil) |> push_event("open-plaid", %{token: token, bank_id: bank_id})
  end

  defp open_plaid(socket, {:error, reason}, _bank_id),
    do: assign(socket, error: "Couldn't reach Plaid: #{reason}")

  defp load(socket) do
    status = Sync.status()

    if status.running and connected?(socket),
      do: Process.send_after(self(), :check_status, @check_every_ms)

    user_id = socket.assigns.user_id
    banks = Banks.list(user_id)

    assign(socket,
      banks: banks,
      has_plaid_keys: Banks.has_plaid_keys?(user_id),
      status: status,
      last_synced_at: banks |> Enum.map(& &1.updated_at) |> Enum.max(DateTime, fn -> nil end),
      institutions: institutions(banks, Accounts.list_open_accounts(user_id), status)
    )
  end

  # The ones with a problem come first.
  defp institutions(banks, accounts, status) do
    accounts_by_bank = Enum.group_by(accounts, & &1.bank_id)

    connected =
      for bank <- banks do
        %{
          name: bank.name,
          bank: bank,
          problem: problem(bank, status),
          accounts: accounts_by_bank[bank.id] || []
        }
      end

    not_connected =
      for {name, accounts} <- Enum.group_by(accounts_by_bank[nil] || [], & &1.institution_name) do
        %{name: name || "Other accounts", bank: nil, problem: nil, accounts: accounts}
      end

    Enum.sort_by(connected ++ not_connected, &{&1.problem == nil, String.downcase(&1.name)})
  end

  defp problem(%{status: "requires_update"}, _status), do: :sign_in_again

  defp problem(bank, status) do
    if not status.running and status.last_started_at != nil and
         DateTime.before?(bank.updated_at, status.last_started_at),
       do: :sync_failed
  end

  def render(assigns) do
    ~H"""
    <Layouts.app current_page={:accounts}>
      <div id="accounts" phx-hook=".PlaidLink">
        <.page_header title="Accounts">
          <span role="status" class="text-muted">
            <span :if={@status.running}>Syncing…</span>
            <span :if={not @status.running and @last_synced_at != nil}>
              Synced <.local_time id="last-synced" at={@last_synced_at} />
            </span>
          </span>
          <:actions>
            <button
              type="button"
              phx-click="sync"
              disabled={@status.running}
              class="button"
            >Sync now</button>
            <button type="button" phx-click="add" class="button">Add institution</button>
            <button :if={@has_plaid_keys} type="button" phx-click="edit_plaid_keys" class="button">Plaid keys</button>
            <button type="button" phx-click="add_by_hand" class="button">Add by hand</button>
          </:actions>
        </.page_header>
        <p :if={not @has_plaid_keys} class="mb-3 text-muted">
          <button type="button" phx-click="edit_plaid_keys" class="accent-link">Add your Plaid keys</button>
          to connect banks and keep them up to date.
        </p>
        <.error_message message={@error} />
        <p :if={@institutions == []} class="text-muted">No accounts yet.</p>
        <section
          :for={institution <- @institutions}
          class="grid gap-x-12 gap-y-2 border-t border-line py-5 md:grid-cols-[1fr_2fr]"
        >
          <div>
            <h2 class="py-1 text-base font-medium">{institution.name}</h2>
            <div :if={institution.problem} class="text-negative">
              Last synced
              <.local_time id={"synced-#{institution.bank.id}"} at={institution.bank.updated_at} />.
              <span :if={institution.problem == :sign_in_again}>Sign in again to keep it up to date.</span>
              <span :if={institution.problem == :sync_failed}>The latest sync failed.</span>
            </div>
            <button
              :if={@has_plaid_keys and institution.problem == :sign_in_again}
              type="button"
              phx-click="reconnect"
              phx-value-id={institution.bank.id}
              class="button mt-2"
            >Sign in again</button>
          </div>
          <p :if={institution.accounts == []} class="py-1.5 text-muted">No open accounts.</p>
          <table :if={institution.accounts != []} class="w-full table-fixed self-start">
            <tbody>
              <tr :for={account <- institution.accounts} class="clickable-row">
                <th class="w-1/2 truncate py-1.5 pr-3 text-left font-normal">
                  <.link navigate={~p"/accounts/#{account.id}"} class="row-link">{account.name}</.link>
                </th>
                <td class="py-1.5 text-muted">{account_type(account.type)}</td>
                <td class="py-1.5 text-right">{money(Accounts.signed_balance(account))}</td>
              </tr>
            </tbody>
          </table>
        </section>
      </div>
      <.modal
        :if={@editing_plaid_keys}
        id="plaid-keys-modal"
        title={if @has_plaid_keys, do: "Replace your Plaid keys", else: "Add your Plaid keys"}
      >
        <form id="plaid-keys-form" phx-submit="save_plaid_keys" class="space-y-4">
          <p class="text-muted">
            You'll find these in <a
              href="https://dashboard.plaid.com/developers/keys"
              target="_blank"
              rel="noopener noreferrer"
              class="accent-link"
            >Plaid's dashboard</a>. They're encrypted when they're saved, and never shown again.
          </p>
          <label class="block">
            <span class="text-muted">Client ID</span>
            <input name="client_id" required autofocus autocomplete="off" class="field w-full" />
          </label>
          <label class="block">
            <span class="text-muted">Production secret</span>
            <input type="password" name="secret" required autocomplete="off" class="field w-full" />
          </label>
          <.error_message message={@plaid_keys_error} />
          <div class="flex justify-end gap-2">
            <button type="button" phx-click="close" class="button">Cancel</button>
            <button class="button-primary">Save</button>
          </div>
        </form>
      </.modal>
      <.live_component
        :if={@adding_by_hand}
        module={ManualAccountModal}
        id="manual-account-modal"
        user_id={@user_id}
        account={nil}
      />
      <script :type={Phoenix.LiveView.ColocatedHook} name=".LocalTime">
        export default {
          mounted() {
            const options = {month: "short", day: "numeric", hour: "numeric", minute: "2-digit"}
            this.el.textContent = new Date(this.el.dateTime).toLocaleString("en-US", options)
          }
        }
      </script>
      <script :type={Phoenix.LiveView.ColocatedHook} name=".PlaidLink">
        const loadPlaid = () => window.Plaid ? Promise.resolve() : new Promise((resolve, reject) => {
          const script = document.createElement("script")
          script.src = "https://cdn.plaid.com/link/v2/stable/link-initialize.js"
          script.onload = resolve
          script.onerror = reject
          document.head.append(script)
        })
        export default {
          mounted() {
            this.handleEvent("open-plaid", async ({token, bank_id}) => {
              await loadPlaid()
              window.Plaid.create({
                token,
                onSuccess: (public_token, metadata) =>
                  this.pushEvent("plaid_finished", {bank_id, public_token, name: metadata.institution?.name})
              }).open()
            })
          }
        }
      </script>
    </Layouts.app>
    """
  end

  attr :id, :string, required: true
  attr :at, DateTime, required: true

  # The browser writes the text and LiveView leaves it alone, so another time needs another id.
  defp local_time(assigns) do
    ~H"""
    <time
      id={"#{@id}-#{DateTime.to_unix(@at)}"}
      datetime={DateTime.to_iso8601(@at)}
      phx-hook=".LocalTime"
      phx-update="ignore"
    ></time>
    """
  end
end
