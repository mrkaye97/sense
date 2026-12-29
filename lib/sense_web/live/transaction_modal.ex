defmodule SenseWeb.TransactionModal do
  @moduledoc """
  A modal for editing one transaction. It tells the page that shows it
  `{TransactionModal, :saved}` after a change and `{TransactionModal, {:edit, id}}`
  to show another transaction, or none when `id` is nil.
  """

  use SenseWeb, :live_component

  alias Sense.{Repayments, Splits, TransactionEditing, Transfers}

  @possible_purchases_limit 8

  def update(assigns, socket) do
    socket = assign(socket, assigns)
    showing_id = socket.assigns[:transaction] && socket.assigns.transaction.id

    if showing_id == socket.assigns.transaction_id do
      {:ok, socket}
    else
      {:ok, load(socket)}
    end
  end

  defp load(socket) do
    transaction = TransactionEditing.get(socket.assigns.user_id, socket.assigns.transaction_id)

    assign(socket,
      transaction: transaction,
      other_side: Transfers.other_side(transaction.id),
      possible_other_sides: Transfers.possible_other_sides(transaction.id),
      parts: Splits.list_parts(transaction.id),
      new_parts: nil,
      purchase: Repayments.purchase(transaction.id),
      repayments: Repayments.list_repayments(transaction.id),
      possible_purchases: nil,
      error: nil
    )
  end

  def handle_event("close", _params, socket) do
    show(nil)
    {:noreply, socket}
  end

  def handle_event("show", %{"id" => id}, socket) do
    show(id)
    {:noreply, socket}
  end

  def handle_event("save", params, socket) do
    %{user_id: user_id, transaction: transaction} = socket.assigns
    close_after_change(socket, TransactionEditing.update(user_id, transaction.id, params))
  end

  def handle_event("delete", _params, socket) do
    %{user_id: user_id, transaction: transaction} = socket.assigns
    close_after_change(socket, TransactionEditing.delete(user_id, transaction.id))
  end

  def handle_event("link_transfer", %{"id" => other_id}, socket) do
    {:noreply, after_change(socket, Transfers.link(socket.assigns.transaction.id, other_id))}
  end

  def handle_event("unlink_transfer", _params, socket) do
    {:noreply, after_change(socket, Transfers.unlink(socket.assigns.other_side.transfer_id))}
  end

  def handle_event("not_a_transfer", _params, socket) do
    TransactionEditing.mark_as_not_a_transfer(socket.assigns.transaction.id)
    {:noreply, after_change(socket, {:ok, nil})}
  end

  def handle_event("find_purchase", params, socket) do
    %{user_id: user_id, transaction: transaction} = socket.assigns
    search = params["search"] || ""

    purchases =
      Repayments.possible_purchases(user_id, transaction.id, search, @possible_purchases_limit)

    {:noreply, assign(socket, possible_purchases: purchases, error: nil)}
  end

  def handle_event("cancel_find_purchase", _params, socket),
    do: {:noreply, assign(socket, possible_purchases: nil, error: nil)}

  def handle_event("link_purchase", %{"id" => purchase_id}, socket) do
    %{user_id: user_id, transaction: transaction} = socket.assigns
    {:noreply, after_change(socket, Repayments.link(user_id, transaction.id, purchase_id))}
  end

  def handle_event("unlink_purchase", _params, socket) do
    {:noreply, after_change(socket, Repayments.unlink(socket.assigns.transaction.id))}
  end

  def handle_event("start_split", _params, socket) do
    {:noreply, assign(socket, new_parts: starting_parts(socket.assigns), error: nil)}
  end

  def handle_event("cancel_split", _params, socket) do
    {:noreply, assign(socket, new_parts: nil, error: nil)}
  end

  def handle_event("change_parts", params, socket) do
    {:noreply, assign(socket, new_parts: parts_from_params(params))}
  end

  def handle_event("add_part", _params, socket) do
    {:noreply,
     update(
       socket,
       :new_parts,
       &(&1 ++ [%{name: "", amount: "", category_id: "", excluded: false}])
     )}
  end

  def handle_event("remove_part", %{"index" => index}, socket) do
    {:noreply, update(socket, :new_parts, &List.delete_at(&1, String.to_integer(index)))}
  end

  def handle_event("save_split", params, socket) do
    %{user_id: user_id, transaction: transaction} = socket.assigns
    new_parts = parts_from_params(params)

    result =
      with {:ok, parts} <- parse_parts(new_parts, transaction),
           do: Splits.split(user_id, transaction.id, parts)

    {:noreply, socket |> assign(new_parts: new_parts) |> after_change(result)}
  end

  def handle_event("spread_over_year", _params, socket) do
    %{user_id: user_id, transaction: transaction} = socket.assigns
    {:noreply, after_change(socket, Splits.spread_over_year(user_id, transaction.id))}
  end

  def handle_event("undo_split", _params, socket) do
    {:noreply, after_change(socket, Splits.undo_split(socket.assigns.transaction.id))}
  end

  defp close_after_change(socket, {:ok, _}) do
    send(self(), {__MODULE__, :saved})
    show(nil)
    {:noreply, socket}
  end

  defp close_after_change(socket, {:error, message}),
    do: {:noreply, assign(socket, error: message)}

  defp after_change(socket, {:ok, _}) do
    send(self(), {__MODULE__, :saved})
    load(socket)
  end

  defp after_change(socket, {:error, message}), do: assign(socket, error: message)

  defp show(id), do: send(self(), {__MODULE__, {:edit, id}})

  # Part amounts are typed as positive numbers, whichever way the money went.
  defp starting_parts(%{parts: [], transaction: transaction}) do
    [
      %{
        name: transaction.name,
        amount: plain_amount(Decimal.abs(transaction.amount)),
        category_id: transaction.category_id,
        excluded: false
      },
      %{name: "", amount: "", category_id: "", excluded: false}
    ]
  end

  defp starting_parts(%{parts: parts, transaction: transaction}) do
    for part <- parts do
      %{part | amount: part.amount |> in_direction_of(transaction) |> plain_amount()}
    end
  end

  defp parts_from_params(params) do
    params
    |> Map.get("parts", %{})
    |> Enum.sort_by(fn {index, _} -> String.to_integer(index) end)
    |> Enum.map(fn {_, part} ->
      %{
        name: part["name"],
        amount: part["amount"],
        category_id: part["category_id"],
        excluded: part["excluded"] == "true"
      }
    end)
  end

  defp parse_parts(parts, transaction) do
    Enum.reduce_while(parts, {:ok, []}, fn part, {:ok, parsed} ->
      case TransactionEditing.parse_amount(part.amount) do
        {:ok, amount} ->
          parsed_part = %{
            name: part.name,
            amount: in_direction_of(amount, transaction),
            category_id: if(part.category_id != "", do: part.category_id),
            excluded: part.excluded,
            date: transaction.date
          }

          {:cont, {:ok, parsed ++ [parsed_part]}}

        error ->
          {:halt, error}
      end
    end)
  end

  defp in_direction_of(amount, %{amount: total}) do
    if Decimal.negative?(total), do: Decimal.negate(amount), else: amount
  end

  defp left_to_assign(parts, transaction) do
    Enum.reduce(parts, Decimal.abs(transaction.amount), fn part, left ->
      case TransactionEditing.parse_amount(part.amount) do
        {:ok, amount} -> Decimal.sub(left, amount)
        {:error, _} -> left
      end
    end)
  end

  defp plain_amount(amount) do
    amount |> Decimal.round(2) |> Decimal.to_string(:normal)
  end

  # A rule looks for this text in the full name, which a merchant from a rule may not be in.
  defp name_for_rule(%{name: name, short_name: short_name}),
    do: if(String.contains?(name, short_name), do: short_name, else: name)

  defp cost_after_repayments(transaction, repayments),
    do: Enum.reduce(repayments, transaction.amount, &Decimal.add(&1.amount, &2))

  defp spread_over_dates?(parts, transaction),
    do: Enum.any?(parts, &(&1.date != transaction.date))

  def render(assigns) do
    ~H"""
    <div>
      <.modal id={@id} title={@transaction.short_name} target={@myself}>
        <:subtitle>
          {@transaction.account_name} · {short_date(@transaction.date)}<span :if={
            @transaction.pending
          }> · pending</span>
        </:subtitle>
        <p class="mb-4 text-2xl">
          {@transaction.amount |> Decimal.negate() |> signed_money()}
        </p>

        <form
          :if={@new_parts == nil}
          id={"transaction-form-#{@transaction.id}"}
          phx-submit="save"
          phx-target={@myself}
          class="space-y-3"
        >
          <label class="block">
            <span class="text-muted">Name</span>
            <input name="name" value={@transaction.name} required autofocus class="field w-full" />
          </label>
          <label
            :if={TransactionEditing.category_editable?(@transaction) and @parts == []}
            class="block"
          >
            <span class="text-muted">Category</span>
            <.category_select
              name="category_id"
              categories={@categories}
              selected={@transaction.category_id}
            />
          </label>
          <div
            :if={TransactionEditing.date_editable?(@transaction)}
            class="grid grid-cols-2 gap-2"
          >
            <label>
              <span class="text-muted">Date</span>
              <input type="date" name="date" value={@transaction.date} required class="field w-full" />
            </label>
            <label :if={TransactionEditing.amount_editable?(@transaction)}>
              <span class="text-muted">Amount (negative for money out)</span>
              <input
                name="amount"
                value={@transaction.amount |> Decimal.negate() |> plain_amount()}
                inputmode="decimal"
                required
                class="field w-full text-right"
              />
            </label>
          </div>
          <label class="block">
            <span class="text-muted">Notes</span>
            <textarea name="notes" rows="2" class="field block w-full">{Phoenix.HTML.Form.normalize_value("textarea", @transaction.notes)}</textarea>
          </label>
          <div :if={@parts == []} class="flex gap-5">
            <label class="flex items-center gap-1.5">
              <input type="hidden" name="excluded" value="false" />
              <input type="checkbox" name="excluded" value="true" checked={@transaction.excluded} />
              Exclude from reports
            </label>
            <label
              :if={not TransactionEditing.transfer?(@transaction)}
              class="flex items-center gap-1.5"
            >
              <input type="hidden" name="one_time" value="false" />
              <input
                type="checkbox"
                name="one_time"
                value="true"
                checked={@transaction.kind == "one_time"}
              /> One-time
            </label>
          </div>
        </form>
        <div :if={@error} class="mt-3"><.error_message message={@error} /></div>

        <.section :if={@other_side} title="Transfer" class="mt-5 border-t border-line pt-4">
          <:actions>
            <button type="button" phx-click="unlink_transfer" phx-target={@myself} class="accent-link">Unlink</button>
          </:actions>
          <button
            type="button"
            phx-click="show"
            phx-value-id={@other_side.transaction_id}
            phx-target={@myself}
            class="cursor-pointer text-left hover:underline"
          >{@other_side.account_name} · {short_date(@other_side.date)} · {@other_side.name}</button>
        </.section>

        <.section
          :if={
            @other_side == nil and
              (@possible_other_sides != [] or TransactionEditing.transfer?(@transaction))
          }
          title="Transfer"
          class="mt-5 border-t border-line pt-4"
        >
          <:actions>
            <button
              :if={TransactionEditing.transfer?(@transaction)}
              type="button"
              phx-click="not_a_transfer"
              phx-target={@myself}
              class="accent-link"
            >Not a transfer</button>
          </:actions>
          <p :if={@possible_other_sides == []} class="text-muted">
            Marked as a transfer. No matching transaction was found in another account.
          </p>
          <ul>
            <li :for={other <- @possible_other_sides} class="flex items-baseline gap-3 py-0.5">
              <span class="min-w-0 truncate" title={other.name}>{other.account_name} · {short_date(
                other.date
              )} · {other.name}</span>
              <button
                type="button"
                phx-click="link_transfer"
                phx-value-id={other.transaction_id}
                phx-target={@myself}
                class="button-link ml-auto shrink-0"
              >Link</button>
            </li>
          </ul>
        </.section>

        <.section :if={@purchase} title="Pays back" class="mt-5 border-t border-line pt-4">
          <:actions>
            <button type="button" phx-click="unlink_purchase" phx-target={@myself} class="accent-link">Unlink</button>
          </:actions>
          <button
            type="button"
            phx-click="show"
            phx-value-id={@purchase.id}
            phx-target={@myself}
            class="cursor-pointer text-left hover:underline"
          >{@purchase.short_name} · {short_date(@purchase.date)} · {money(@purchase.amount)}</button>
          <p class="mt-1 text-xs text-muted">
            Reports count this on the date and in the category of the purchase.
          </p>
        </.section>

        <.section
          :if={@possible_purchases}
          title="Which purchase does this pay back?"
          class="mt-5 border-t border-line pt-4"
        >
          <:actions>
            <button
              type="button"
              phx-click="cancel_find_purchase"
              phx-target={@myself}
              class="accent-link"
            >Cancel</button>
          </:actions>
          <form
            id="purchase-search"
            phx-change="find_purchase"
            phx-submit="find_purchase"
            phx-target={@myself}
          >
            <input
              type="search"
              name="search"
              placeholder="Name, note or amount"
              aria-label="Search purchases"
              phx-debounce="200"
              phx-mounted={JS.focus()}
              class="field mb-2 w-full"
            />
          </form>
          <p :if={@possible_purchases == []} class="text-muted">
            No purchase in the year before this matches.
          </p>
          <ul id="possible-purchases">
            <li :for={purchase <- @possible_purchases} class="flex items-baseline gap-3 py-0.5">
              <span class="min-w-0 truncate" title={purchase.short_name}>{purchase.short_name}</span>
              <span class="shrink-0 text-muted">{short_date(purchase.date)}</span>
              <span class="ml-auto shrink-0">{money(purchase.amount)}</span>
              <button
                type="button"
                phx-click="link_purchase"
                phx-value-id={purchase.id}
                phx-target={@myself}
                class="button-link shrink-0"
              >Link</button>
            </li>
          </ul>
        </.section>

        <.section :if={@repayments != []} title="Paid back" class="mt-5 border-t border-line pt-4">
          <:actions>
            <span class="text-muted">Cost you {@transaction
            |> cost_after_repayments(@repayments)
            |> money()}</span>
          </:actions>
          <ul id="repayments">
            <li :for={repayment <- @repayments} class="flex gap-3 py-0.5">
              <button
                type="button"
                phx-click="show"
                phx-value-id={repayment.id}
                phx-target={@myself}
                class="min-w-0 cursor-pointer truncate hover:underline"
              >{repayment.short_name}</button>
              <span class="shrink-0 text-muted">{short_date(repayment.date)}</span>
              <span class="ml-auto">{repayment.amount |> Decimal.negate() |> signed_money()}</span>
            </li>
          </ul>
        </.section>

        <.section
          :if={@transaction.split_from_id}
          title="Split"
          class="mt-5 border-t border-line pt-4"
        >
          <button
            type="button"
            phx-click="show"
            phx-value-id={@transaction.split_from_id}
            phx-target={@myself}
            class="button-link"
          >Part of a split transaction. Show the original.</button>
        </.section>

        <.section
          :if={@parts != [] or @new_parts}
          title="Split"
          class="mt-5 border-t border-line pt-4"
        >
          <:actions>
            <span :if={@new_parts == nil} class="flex gap-3">
              <button
                :if={not spread_over_dates?(@parts, @transaction)}
                type="button"
                phx-click="start_split"
                phx-target={@myself}
                class="accent-link"
              >Edit</button>
              <button
                type="button"
                phx-click="undo_split"
                phx-target={@myself}
                class="accent-link"
              >Undo</button>
            </span>
          </:actions>
          <ul :if={@new_parts == nil}>
            <li :for={part <- @parts} class={["flex gap-3 py-0.5", part.excluded && "text-muted"]}>
              <button
                type="button"
                phx-click="show"
                phx-value-id={part.id}
                phx-target={@myself}
                class="min-w-0 cursor-pointer truncate hover:underline"
              >{part.name}</button>
              <span class="text-muted">{part.category_name}</span>
              <span class="ml-auto">{part.amount |> Decimal.negate() |> signed_money()}</span>
            </li>
          </ul>
          <form
            :if={@new_parts}
            id="split-form"
            phx-change="change_parts"
            phx-submit="save_split"
            phx-target={@myself}
            class="space-y-2"
          >
            <fieldset
              :for={{part, index} <- Enum.with_index(@new_parts)}
              class="grid grid-cols-[1fr_6rem] gap-1.5 border-b border-line pb-2"
            >
              <input
                name={"parts[#{index}][name]"}
                value={part.name}
                placeholder="Name"
                aria-label="Name"
                class="field"
              />
              <input
                name={"parts[#{index}][amount]"}
                value={part.amount}
                placeholder="0.00"
                inputmode="decimal"
                aria-label="Amount"
                class="field text-right"
              />
              <.category_select
                name={"parts[#{index}][category_id]"}
                categories={@categories}
                selected={part.category_id}
              />
              <div class="flex items-center justify-between">
                <label class="flex items-center gap-1">
                  <input
                    type="checkbox"
                    name={"parts[#{index}][excluded]"}
                    value="true"
                    checked={part.excluded}
                  /> Exclude
                </label>
                <button
                  type="button"
                  phx-click="remove_part"
                  phx-value-index={index}
                  phx-target={@myself}
                  aria-label="Remove part"
                  class="button-link"
                >×</button>
              </div>
            </fieldset>
            <div class="flex items-center gap-3">
              <button class="button-primary">Save split</button>
              <button type="button" phx-click="add_part" phx-target={@myself} class="button-link">Add part</button>
              <button type="button" phx-click="cancel_split" phx-target={@myself} class="button-link">Cancel</button>
              <span class="ml-auto text-muted">{money(left_to_assign(@new_parts, @transaction))} left</span>
            </div>
          </form>
        </.section>

        <footer :if={@new_parts == nil} class="mt-5 space-y-4 border-t border-line pt-4">
          <div class="flex flex-wrap gap-x-5 gap-y-2">
            <button
              :if={Splits.splittable?(@transaction) and @parts == []}
              type="button"
              phx-click="start_split"
              phx-target={@myself}
              class="button-link"
            >Split into parts</button>
            <button
              :if={
                Repayments.repayment?(@transaction) and @purchase == nil and
                  @possible_purchases == nil
              }
              type="button"
              phx-click="find_purchase"
              phx-target={@myself}
              class="button-link"
            >Link to a purchase</button>
            <button
              :if={Splits.splittable?(@transaction) and @parts == []}
              type="button"
              phx-click="spread_over_year"
              phx-target={@myself}
              data-confirm={"Spread this over the 12 months of #{@transaction.date.year}?"}
              class="button-link"
            >Spread over the year</button>
            <.link
              navigate={
                ~p"/rules?#{%{name: name_for_rule(@transaction), category_id: @transaction.category_id || ""}}"
              }
              class="button-link"
            >Create a rule</.link>
          </div>
          <div class="flex items-center gap-2">
            <button
              :if={TransactionEditing.deletable?(@transaction)}
              type="button"
              phx-click="delete"
              phx-target={@myself}
              data-confirm="Delete this transaction?"
              class="button-link text-negative"
            >Delete</button>
            <button type="button" phx-click="close" phx-target={@myself} class="button ml-auto">Cancel</button>
            <button form={"transaction-form-#{@transaction.id}"} class="button-primary">Save</button>
          </div>
        </footer>
      </.modal>
    </div>
    """
  end
end
