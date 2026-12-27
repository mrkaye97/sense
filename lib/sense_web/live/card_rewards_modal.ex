defmodule SenseWeb.CardRewardsModal do
  @moduledoc """
  A modal for the reward rates of a credit card. It tells the page that shows it
  `{CardRewardsModal, :saved}` or `{CardRewardsModal, :closed}`.
  """

  use SenseWeb, :live_component

  alias Sense.CardRewards

  @empty_rate %{rate: "", category_id: "", names: "", yearly_limit: ""}

  def mount(socket), do: {:ok, assign(socket, error: nil)}

  def update(assigns, socket) do
    socket = assign(socket, assigns)
    {:ok, if(socket.assigns[:rates], do: socket, else: assign(socket, starting_values(assigns)))}
  end

  defp starting_values(%{terms: nil}), do: [cents_per_point: "1", rates: [@empty_rate]]

  defp starting_values(%{terms: terms}) do
    rates =
      for rate <- terms.rates do
        %{
          rate: text(rate.rate),
          category_id: rate.category_id || "",
          names: Enum.join(rate.names, ", "),
          yearly_limit: text(rate.yearly_limit)
        }
      end

    [cents_per_point: text(terms.cents_per_point), rates: rates]
  end

  defp text(nil), do: ""
  defp text(number), do: quantity(number)

  def handle_event("close", _params, socket) do
    send(self(), {__MODULE__, :closed})
    {:noreply, socket}
  end

  def handle_event("change", params, socket), do: {:noreply, assign_params(socket, params)}

  def handle_event("add_rate", _params, socket) do
    {:noreply, update(socket, :rates, &(&1 ++ [@empty_rate]))}
  end

  def handle_event("remove_rate", %{"index" => index}, socket) do
    {:noreply, update(socket, :rates, &List.delete_at(&1, String.to_integer(index)))}
  end

  def handle_event("save", params, socket) do
    socket = assign_params(socket, params)
    %{user_id: user_id, account_id: account_id} = socket.assigns

    case CardRewards.save_terms(
           user_id,
           account_id,
           socket.assigns.cents_per_point,
           socket.assigns.rates
         ) do
      {:ok, _} ->
        send(self(), {__MODULE__, :saved})
        {:noreply, socket}

      {:error, message} ->
        {:noreply, assign(socket, error: message)}
    end
  end

  defp assign_params(socket, params) do
    rates =
      params
      |> Map.get("rates", %{})
      |> Enum.sort_by(fn {index, _} -> String.to_integer(index) end)
      |> Enum.map(fn {_, rate} ->
        %{
          rate: rate["rate"],
          category_id: rate["category_id"],
          names: rate["names"],
          yearly_limit: rate["yearly_limit"]
        }
      end)

    assign(socket, cents_per_point: params["cents_per_point"], rates: rates)
  end

  def render(assigns) do
    ~H"""
    <div>
      <.modal id={@id} title="Reward rates" target={@myself} wide>
        <form
          id="card-rewards-form"
          phx-change="change"
          phx-submit="save"
          phx-target={@myself}
          class="space-y-4"
        >
          <label class="block">
            <span class="text-muted">Cents per point</span>
            <input
              name="cents_per_point"
              value={@cents_per_point}
              inputmode="decimal"
              placeholder="Cash back"
              class="field w-full"
            />
            <span class="mt-1 block text-muted">Leave it empty for a cash back card.</span>
          </label>
          <fieldset
            :for={{rate, index} <- Enum.with_index(@rates)}
            class="space-y-2 border-t border-line pt-3"
          >
            <div class="grid gap-3 sm:grid-cols-3">
              <label>
                <span class="text-muted">Points per dollar, or % back</span>
                <input
                  name={"rates[#{index}][rate]"}
                  value={rate.rate}
                  inputmode="decimal"
                  required
                  class="field w-full"
                />
              </label>
              <label>
                <span class="text-muted">Category</span>
                <.category_select
                  name={"rates[#{index}][category_id]"}
                  categories={@categories}
                  selected={rate.category_id}
                  empty_label="None"
                />
              </label>
              <label>
                <span class="text-muted">Limit per calendar year</span>
                <input
                  name={"rates[#{index}][yearly_limit]"}
                  value={rate.yearly_limit}
                  inputmode="decimal"
                  placeholder="None"
                  class="field w-full"
                />
              </label>
            </div>
            <label class="block">
              <span class="text-muted">Merchants, separated by commas</span>
              <input name={"rates[#{index}][names]"} value={rate.names} class="field w-full" />
            </label>
            <button
              type="button"
              phx-click="remove_rate"
              phx-value-index={index}
              phx-target={@myself}
              class="button-link"
            >
              Remove
            </button>
          </fieldset>
          <button type="button" phx-click="add_rate" phx-target={@myself} class="button">
            Add a rate
          </button>
          <p class="text-muted">
            A rate without a category or merchants is for everything else. A merchant's rate comes before a category's.
          </p>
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
