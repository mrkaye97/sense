defmodule SenseWeb.ManualAccountModal do
  @moduledoc """
  A modal for an account that no bank reports. It adds one when `account` is nil. It
  tells the page that shows it `{ManualAccountModal, {:saved, account_id}}` after a
  change and `{ManualAccountModal, :closed}` when it should be hidden.
  """

  use SenseWeb, :live_component

  alias Sense.{ManualAccounts, Today}

  def mount(socket), do: {:ok, assign(socket, error: nil)}

  def update(assigns, socket) do
    socket = assign(socket, assigns)

    {:ok,
     if(socket.assigns[:params],
       do: socket,
       else: assign(socket, params: starting_params(assigns.account))
     )}
  end

  defp starting_params(nil), do: %{"subtype" => hd(ManualAccounts.types()).subtype}

  defp starting_params(account) do
    contribution = account.paycheck_contribution

    %{
      "name" => account.name,
      "institution_name" => account.institution_name,
      "subtype" => account.subtype,
      "balance" => plain_amount(account.balance),
      "paycheck_contribution" => contribution && plain_amount(contribution)
    }
  end

  defp plain_amount(amount), do: amount |> Decimal.round(2) |> Decimal.to_string(:normal)

  def handle_event("close", _params, socket) do
    send(self(), {__MODULE__, :closed})
    {:noreply, socket}
  end

  def handle_event("change", params, socket) do
    {:noreply, update(socket, :params, &Map.merge(&1, params))}
  end

  def handle_event("save", params, socket) do
    %{user_id: user_id, account: account} = socket.assigns
    today = Today.date(user_id)

    result =
      if account,
        do: ManualAccounts.update(user_id, account.id, params, today),
        else: ManualAccounts.create(user_id, params, today)

    case result do
      {:ok, id} ->
        send(self(), {__MODULE__, {:saved, id}})
        {:noreply, socket}

      {:error, message} ->
        {:noreply, socket |> update(:params, &Map.merge(&1, params)) |> assign(error: message)}
    end
  end

  def render(assigns) do
    ~H"""
    <div>
      <.modal
        id={@id}
        title={if @account, do: "Edit account", else: "Add account by hand"}
        target={@myself}
      >
        <form
          id="manual-account-form"
          phx-change="change"
          phx-submit="save"
          phx-target={@myself}
          class="space-y-4"
        >
          <div class="grid gap-3 sm:grid-cols-2">
            <label>
              <span class="text-muted">Name</span>
              <input name="name" value={@params["name"]} required autofocus class="field w-full" />
            </label>
            <label>
              <span class="text-muted">Institution</span>
              <input
                name="institution_name"
                value={@params["institution_name"]}
                placeholder="Optional"
                class="field w-full"
              />
            </label>
            <label :if={@account == nil}>
              <span class="text-muted">Type</span>
              <select name="subtype" class="field w-full">
                <option
                  :for={type <- ManualAccounts.types()}
                  value={type.subtype}
                  selected={type.subtype == @params["subtype"]}
                >
                  {type.label}
                </option>
              </select>
            </label>
            <label>
              <span class="text-muted">Balance today</span>
              <input
                name="balance"
                value={@params["balance"]}
                inputmode="decimal"
                required
                class="field w-full"
              />
            </label>
          </div>
          <label :if={ManualAccounts.paid_from_paycheck?(@params["subtype"])} class="block">
            <span class="text-muted">Contribution from each paycheck</span>
            <input
              name="paycheck_contribution"
              value={@params["paycheck_contribution"]}
              inputmode="decimal"
              placeholder="None"
              class="field w-full"
            />
            <span class="mt-1 block text-muted">
              Added on the 15th and the last day of each month, or the Friday before a weekend.
            </span>
          </label>
          <.error_message message={@error} />
          <div class="flex justify-end gap-2">
            <button type="button" phx-click="close" phx-target={@myself} class="button">Cancel</button>
            <button class="button-primary">Save</button>
          </div>
        </form>
      </.modal>
    </div>
    """
  end
end
