defmodule SenseWeb.CategoryModal do
  @moduledoc """
  A modal for editing a top-level category and its subcategories, or for adding one
  when `category_id` is "new". It tells the page that shows it `{CategoryModal, :saved}`
  after a change and `{CategoryModal, :closed}` when it should be hidden.
  """

  use SenseWeb, :live_component

  import SenseWeb.CategoryIcon

  alias Sense.Categories

  @new_category %{id: nil, name: "", color: "#4da568", transaction_count: 0}
  @new_subcategory %{id: "", name: "", move_to: "", transaction_count: 0}

  def mount(socket) do
    {:ok, assign(socket, deleting: false, removed_count: 0, error: nil)}
  end

  def update(assigns, socket) do
    socket = assign(socket, assigns)
    {:ok, if(socket.assigns[:category], do: socket, else: load(socket))}
  end

  defp load(socket) do
    %{category_id: category_id, categories: categories} = socket.assigns

    category =
      if category_id == "new",
        do: @new_category,
        else: %{} = Enum.find(categories, &(&1.id == category_id))

    assign(socket,
      category: category,
      name: category.name,
      color: category.color,
      parent_id: "",
      possible_parents: Enum.filter(categories, &(&1.parent_id == nil and &1.id != category.id)),
      subcategories:
        for(
          subcategory <- categories,
          category.id != nil and subcategory.parent_id == category.id,
          do: Map.put(subcategory, :move_to, "")
        )
    )
  end

  def handle_event("close", _params, socket) do
    send(self(), {__MODULE__, :closed})
    {:noreply, socket}
  end

  def handle_event("change", params, socket), do: {:noreply, assign_typed(socket, params)}

  def handle_event("add_subcategory", _params, socket) do
    {:noreply, update(socket, :subcategories, &(&1 ++ [@new_subcategory]))}
  end

  def handle_event("remove_subcategory", %{"index" => index}, socket) do
    {removed, subcategories} =
      List.pop_at(socket.assigns.subcategories, String.to_integer(index))

    {:noreply,
     socket
     |> assign(subcategories: subcategories)
     |> update(:removed_count, &(&1 + removed.transaction_count))}
  end

  def handle_event("save", params, socket) do
    socket = assign_typed(socket, params)
    %{user_id: user_id, category: category, subcategories: subcategories} = socket.assigns

    {:noreply,
     show_result(
       socket,
       Categories.save_with_subcategories(user_id, category.id, params, subcategories)
     )}
  end

  def handle_event("ask_delete", _params, socket) do
    {:noreply, assign(socket, deleting: true, error: nil)}
  end

  def handle_event("keep", _params, socket) do
    {:noreply, assign(socket, deleting: false, error: nil)}
  end

  def handle_event("delete", %{"replacement_id" => replacement_id}, socket) do
    %{user_id: user_id, category: category} = socket.assigns
    replacement_id = if replacement_id != "", do: replacement_id
    {:noreply, show_result(socket, Categories.delete(user_id, category.id, replacement_id))}
  end

  defp assign_typed(socket, params) do
    names = params["subcategory_names"] || %{}
    move_to = params["subcategory_move_to"] || %{}

    subcategories =
      for {subcategory, index} <- Enum.with_index(socket.assigns.subcategories) do
        %{
          subcategory
          | name: names[to_string(index)] || subcategory.name,
            move_to: move_to[to_string(index)] || ""
        }
      end

    assign(socket,
      name: params["name"],
      color: params["color"],
      parent_id: params["parent_id"] || "",
      subcategories: subcategories
    )
  end

  defp show_result(socket, {:ok, _}) do
    send(self(), {__MODULE__, :saved})
    socket
  end

  defp show_result(socket, {:error, message}), do: assign(socket, error: message)

  defp title(%{category: %{id: nil}}), do: "New category"
  defp title(%{deleting: true, category: category}), do: "Delete #{category.name}?"
  defp title(%{category: category}), do: category.name

  defp transactions(1), do: "1 transaction"
  defp transactions(count), do: "#{whole_number(count)} transactions"

  def render(assigns) do
    ~H"""
    <div>
      <.modal id={@id} title={title(assigns)} target={@myself}>
        <:icon :if={@category.id}><.category_icon name={@category.name} color={@color} /></:icon>
        <:subtitle :if={@category.id}>
          {transactions(
            Enum.sum_by([@category | @subcategories], & &1.transaction_count) + @removed_count
          )}
        </:subtitle>

        <form
          :if={@deleting}
          id="delete-category"
          phx-submit="delete"
          phx-target={@myself}
          class="space-y-4"
        >
          <label class="block">
            <span class="text-muted">Move everything in it to</span>
            <.category_select
              name="replacement_id"
              label="Move everything in it to"
              categories={Enum.reject(@categories, &(&1.id == @category.id))}
            />
          </label>
          <.error_message message={@error} />
          <div class="flex justify-end gap-2">
            <button type="button" phx-click="keep" phx-target={@myself} class="button">Keep it</button>
            <button class="button text-negative">Delete</button>
          </div>
        </form>

        <form
          :if={not @deleting}
          id="category-form"
          phx-change="change"
          phx-submit="save"
          phx-target={@myself}
          class="space-y-4"
        >
          <div class="flex gap-2">
            <label class="flex-1">
              <span class="text-muted">Name</span>
              <input name="name" value={@name} required autofocus class="field w-full" />
            </label>
            <label>
              <span class="block text-muted">Color</span>
              <input type="color" name="color" value={@color} class="field h-7.5 w-13 px-1" />
            </label>
          </div>
          <label :if={@subcategories == []} class="block">
            <span class="text-muted">Parent</span>
            <.category_select
              name="parent_id"
              label="Parent"
              empty_label="No parent"
              selected={@parent_id}
              categories={@possible_parents}
            />
          </label>
          <fieldset class="min-w-0 space-y-2 border-t border-line pt-3">
            <legend class="float-left mb-2 w-full text-muted">Subcategories</legend>
            <div
              :for={{subcategory, index} <- Enum.with_index(@subcategories)}
              class="clear-both flex items-center gap-3"
            >
              <input
                name={"subcategory_names[#{index}]"}
                value={subcategory.name}
                aria-label="Subcategory name"
                placeholder="Name"
                required
                phx-mounted={subcategory.id == "" && JS.focus()}
                class="field min-w-0 flex-1"
              />
              <select
                :if={subcategory.id != ""}
                name={"subcategory_move_to[#{index}]"}
                aria-label={"Parent of #{subcategory.name}"}
                class="field w-36"
              >
                <option value="">Keep here</option>
                <option value="top_level" selected={subcategory.move_to == "top_level"}>
                  No parent
                </option>
                <option
                  :for={parent <- @possible_parents}
                  value={parent.id}
                  selected={parent.id == subcategory.move_to}
                >
                  Move to {parent.name}
                </option>
              </select>
              <button
                type="button"
                phx-click="remove_subcategory"
                phx-value-index={index}
                phx-target={@myself}
                aria-label={"Remove #{subcategory.name}"}
                class="button-link px-1"
              >×</button>
            </div>
            <p :if={@removed_count > 0} role="status" class="clear-both text-muted">
              Saving moves {transactions(@removed_count)} to {@name} itself.
            </p>
            <button
              type="button"
              phx-click="add_subcategory"
              phx-target={@myself}
              class="button-link clear-both block"
            >Add subcategory</button>
          </fieldset>
          <.error_message message={@error} />
          <div class="flex items-center gap-2">
            <button
              :if={@category.id}
              type="button"
              phx-click="ask_delete"
              phx-target={@myself}
              class="button-link"
            >Delete</button>
            <button type="button" phx-click="close" phx-target={@myself} class="button ml-auto">Cancel</button>
            <button class="button-primary">Save</button>
          </div>
        </form>
      </.modal>
    </div>
    """
  end
end
