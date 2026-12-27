defmodule SenseWeb.RulesLive do
  use SenseWeb, :live_view

  import SenseWeb.CategoryIcon

  alias Sense.{Accounts, Categories, RuleConditions, Rules, Transactions}

  @type_labels %{
    "transaction_name" => "Name",
    "transaction_amount" => "Amount",
    "transaction_type" => "Type",
    "transaction_account" => "Account",
    "transaction_notes" => "Notes"
  }

  @operator_labels %{
    "like" => "contains",
    "not_like" => "doesn't contain",
    "starts_with" => "starts with",
    "ends_with" => "ends with",
    "=" => "is",
    "!=" => "is not",
    "matches_regex" => "matches regex",
    "is_null" => "is empty",
    "is_not_null" => "is not empty",
    ">" => "is more than",
    ">=" => "is at least",
    "<" => "is less than",
    "<=" => "is at most"
  }

  @new_condition %{type: "transaction_name", operator: "like", value: ""}

  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: "Rules",
       categories: Categories.list(socket.assigns.user_id),
       merchant_names: Transactions.list_merchant_names(socket.assigns.user_id),
       accounts: Accounts.list_open_accounts(socket.assigns.user_id),
       type_labels: @type_labels,
       operator_labels: @operator_labels,
       message: nil,
       editing: nil,
       error: nil,
       search: ""
     )
     |> load()}
  end

  def handle_params(%{"name" => name} = params, _uri, socket) do
    actions =
      if params["category_id"] in [nil, ""],
        do: %{},
        else: %{set_category_id: params["category_id"]}

    {:noreply, start_editing(socket, new_rule(socket, name, actions))}
  end

  def handle_params(_params, _uri, socket), do: {:noreply, socket}

  def handle_event("search", %{"search" => search}, socket),
    do: {:noreply, assign(socket, search: String.trim(search))}

  def handle_event("new", _params, socket) do
    {:noreply, start_editing(socket, new_rule(socket, "", %{}))}
  end

  def handle_event("edit", %{"id" => id}, socket),
    do: {:noreply, start_editing(socket, Rules.get(socket.assigns.user_id, id))}

  def handle_event("close", _params, socket),
    do: {:noreply, assign(socket, editing: nil, error: nil)}

  def handle_event("change", params, socket) do
    {:noreply,
     socket
     |> assign(editing: rule_from_params(params, socket.assigns.editing))
     |> count_matches()}
  end

  def handle_event("add_condition", _params, socket) do
    {:noreply, update_groups(socket, &(&1 ++ [[@new_condition]]))}
  end

  def handle_event("add_alternative", %{"group" => group}, socket) do
    {:noreply,
     update_groups(
       socket,
       &List.update_at(&1, String.to_integer(group), fn g -> g ++ [@new_condition] end)
     )}
  end

  def handle_event("remove_condition", %{"group" => group, "index" => index}, socket) do
    {:noreply,
     socket
     |> update_groups(fn groups ->
       groups
       |> List.update_at(String.to_integer(group), &List.delete_at(&1, String.to_integer(index)))
       |> Enum.reject(&(&1 == []))
     end)
     |> count_matches()}
  end

  def handle_event("save", params, socket) do
    rule = rule_from_params(params, socket.assigns.editing)

    case Rules.save(socket.assigns.user_id, rule) do
      {:ok, _} ->
        {:noreply, socket |> assign(editing: nil, error: nil, message: "Rule saved.") |> load()}

      {:error, message} ->
        {:noreply, assign(socket, editing: rule, error: message)}
    end
  end

  def handle_event("toggle_active", %{"id" => id}, socket) do
    rule = Enum.find(socket.assigns.rules, &(&1.id == id))
    Rules.set_active(id, not rule.active)
    {:noreply, load(socket)}
  end

  def handle_event("move", %{"id" => id, "position" => position}, socket) do
    Rules.move(socket.assigns.user_id, id, position)
    {:noreply, load(socket)}
  end

  def handle_event("delete", %{"id" => id}, socket) do
    Rules.delete(socket.assigns.user_id, id)
    {:noreply, socket |> assign(editing: nil) |> load()}
  end

  def handle_event("run", _params, socket) do
    {:noreply, assign(socket, message: "Made #{Rules.run(socket.assigns.user_id)} changes.")}
  end

  defp load(socket), do: assign(socket, rules: Rules.list(socket.assigns.user_id))

  defp matches_search?(rule, search, accounts, categories) do
    category = Enum.find(categories, &(&1.id == rule.actions[:set_category_id]))
    conditions = List.flatten(rule.groups)

    [
      rule.name,
      rule.actions[:set_name],
      rule.actions[:set_merchant_name],
      category && category.full_name
    ]
    |> Enum.concat(Enum.map(conditions, &condition_value_text(&1, accounts)))
    |> Enum.any?(&(&1 && String.contains?(String.downcase(&1), String.downcase(search))))
  end

  defp new_rule(socket, name, actions) do
    %{
      id: nil,
      name: name,
      position: length(socket.assigns.rules) + 1,
      groups: [[%{@new_condition | value: name}]],
      actions: actions
    }
  end

  defp start_editing(socket, rule) do
    socket |> assign(editing: rule, error: nil, message: nil) |> count_matches()
  end

  defp update_groups(socket, change) do
    update(socket, :editing, &%{&1 | groups: change.(&1.groups)})
  end

  defp count_matches(socket) do
    complete? = fn condition ->
      condition.value not in [nil, ""] and condition.operator != "matches_regex" and
        (condition.type != "transaction_amount" or match?({_, ""}, Decimal.parse(condition.value)))
    end

    rule = socket.assigns.editing

    count =
      if rule.groups != [] and rule.groups |> List.flatten() |> Enum.all?(complete?),
        do: socket.assigns.user_id |> Rules.matching_transaction_ids(rule) |> MapSet.size()

    assign(socket, match_count: count)
  end

  defp rule_from_params(params, editing) do
    groups =
      for {_, group} <- in_order(params["groups"]) do
        for {_, condition} <- in_order(group) do
          operators = RuleConditions.operators(condition["type"])

          %{
            type: condition["type"],
            operator:
              if(condition["operator"] in operators,
                do: condition["operator"],
                else: hd(operators)
              ),
            value: String.trim(condition["value"] || "")
          }
        end
      end

    actions =
      for type <- [
            :set_category_id,
            :set_name,
            :set_merchant_name,
            :set_investment_activity_label
          ],
          value = String.trim(params["#{type}"] || ""),
          value != "",
          into: %{},
          do: {type, value}

    actions =
      for type <- [:exclude, :spread_over_year],
          params["#{type}"] == "true",
          into: actions,
          do: {type, true}

    name = String.trim(params["name"] || "")

    position =
      case Integer.parse(params["position"] || "") do
        {position, _} -> max(position, 1)
        :error -> editing.position
      end

    %{
      editing
      | name: if(name != "", do: name),
        position: position,
        groups: groups,
        actions: actions
    }
  end

  defp in_order(nil), do: []
  defp in_order(indexed), do: Enum.sort_by(indexed, fn {index, _} -> String.to_integer(index) end)

  defp condition_value_text(%{operator: operator}, _accounts)
       when operator in ["is_null", "is_not_null"],
       do: nil

  defp condition_value_text(%{type: "transaction_account", value: id}, accounts) do
    case Enum.find(accounts, &(&1.id == id)) do
      nil -> "(deleted)"
      account -> account.name
    end
  end

  defp condition_value_text(%{type: "transaction_amount", value: value}, _accounts),
    do: value |> Decimal.new() |> money()

  defp condition_value_text(%{value: value}, _accounts), do: value

  defp describe_action({:set_name, name}), do: "Rename to “#{name}”"
  defp describe_action({:set_merchant_name, name}), do: "Merchant is “#{name}”"
  defp describe_action({:exclude, _}), do: "Exclude from reports"
  defp describe_action({:spread_over_year, _}), do: "Spread over the year"
  defp describe_action({:set_investment_activity_label, label}), do: "Label as #{label}"

  def render(assigns) do
    ~H"""
    <Layouts.app current_page={:rules}>
      <.page_header title="Rules">
        <p :if={@message} role="status" class="text-positive">{@message}</p>
        <:actions>
          <form id="rule-search" phx-change="search" phx-submit="search" class="min-w-0">
            <input
              type="search"
              name="search"
              value={@search}
              placeholder="Search rules"
              aria-label="Search rules"
              phx-debounce="200"
              class="field w-full sm:w-44"
            />
          </form>
          <button type="button" phx-click="run" phx-disable-with="Running…" class="button">Run now</button>
          <button type="button" phx-click="new" class="button">New rule</button>
        </:actions>
      </.page_header>
      <p class="mb-5 text-muted">
        Rules run in this order. The first rule that matches a transaction decides. Your own edits are never changed.
        A category that no rule sets is guessed from earlier transactions.
      </p>
      <p :if={@rules == []} class="text-muted">No rules yet.</p>
      <div
        :if={@rules != []}
        class={[row_columns(), "pb-1 text-muted max-sm:hidden"]}
        aria-hidden="true"
      >
        <span></span>
        <span>When</span>
        <span>Then</span>
        <span class="text-right">On</span>
      </div>
      <ol id="rules" phx-hook=".Reorder">
        <li
          :for={rule <- @rules}
          :if={@search == "" or matches_search?(rule, @search, @accounts, @categories)}
          id={"rule-#{rule.id}"}
          data-id={rule.id}
          class={[row_columns(), "clickable-row min-h-10.5 py-1.5"]}
        >
          <span
            :if={@search == ""}
            id={"move-#{rule.id}"}
            draggable="true"
            role="button"
            tabindex="0"
            title="Drag to move, or use the arrow keys"
            aria-label={"Move rule #{rule.position} with the up and down arrow keys"}
            class="relative z-1 flex cursor-grab items-center gap-1.5 self-stretch text-muted hover:text-text max-sm:hidden"
          ><span aria-hidden="true">⠿</span>{rule.position}</span>
          <span :if={@search != ""} class="text-muted max-sm:hidden">{rule.position}</span>
          <div class={["min-w-0 wrap-anywhere", not rule.active && "opacity-50"]}>
            <button
              type="button"
              phx-click="edit"
              phx-value-id={rule.id}
              class="row-link text-left"
            ><.conditions groups={rule.groups} accounts={@accounts} /></button>
          </div>
          <div class={["min-w-0 max-sm:col-start-1", not rule.active && "opacity-50"]}>
            <.changes actions={rule.actions} categories={@categories} />
          </div>
          <input
            type="checkbox"
            id={"active-#{rule.id}"}
            checked={rule.active}
            phx-click="toggle_active"
            phx-value-id={rule.id}
            aria-label={"Rule #{rule.position} is on"}
            class="relative z-1 justify-self-end max-sm:col-start-2 max-sm:row-start-1"
          />
        </li>
      </ol>
      <script :type={Phoenix.LiveView.ColocatedHook} name=".Reorder">
        export default {
          mounted() {
            const place = row => [...this.el.children].indexOf(row) + 1
            const move = (row, position, done) =>
              this.pushEvent("move", {id: row.dataset.id, position}, done)
            let dragged, originalPlace, originalNext

            this.el.addEventListener("dragstart", event => {
              if (!event.target.draggable) return
              dragged = event.target.closest("li")
              originalPlace = place(dragged)
              originalNext = dragged.nextElementSibling
              event.dataTransfer.effectAllowed = "move"
              event.dataTransfer.setData("text/plain", "")
              event.dataTransfer.setDragImage(dragged, 0, dragged.offsetHeight / 2)
            })
            // Without this, letting go right after a row moves under the pointer cancels the drop.
            this.el.addEventListener("dragenter", event => {
              if (dragged) event.preventDefault()
            })
            this.el.addEventListener("dragover", event => {
              if (!dragged) return
              event.preventDefault()
              const row = event.target.closest("li")
              if (!row || row === dragged) return
              const {top, height} = row.getBoundingClientRect()
              const next = event.clientY < top + height / 2 ? row : row.nextElementSibling
              if (next !== dragged && next !== dragged.nextElementSibling) this.el.insertBefore(dragged, next)
            })
            this.el.addEventListener("drop", event => {
              if (!dragged) return
              event.preventDefault()
              if (place(dragged) !== originalPlace) move(dragged, place(dragged))
              dragged = null
            })
            this.el.addEventListener("dragend", () => {
              if (dragged) this.el.insertBefore(dragged, originalNext)
              dragged = null
            })
            this.el.addEventListener("keydown", event => {
              const change = {ArrowUp: -1, ArrowDown: 1}[event.key]
              if (!change || !event.target.draggable) return
              event.preventDefault()
              const row = event.target.closest("li")
              const position = place(row) + change
              if (position < 1 || position > this.el.children.length) return
              move(row, position, () => document.getElementById(event.target.id).focus())
            })
          }
        }
      </script>
      <.rule_modal :if={@editing} {assigns} />
    </Layouts.app>
    """
  end

  defp row_columns do
    "grid grid-cols-[minmax(0,1fr)_1.5rem] items-center gap-x-4 gap-y-1 sm:grid-cols-[3rem_minmax(0,3fr)_minmax(0,2fr)_1.5rem]"
  end

  attr :groups, :list, required: true
  attr :accounts, :list, required: true

  defp conditions(assigns) do
    assigns =
      assign(assigns,
        type_labels: @type_labels,
        operator_labels: @operator_labels,
        has_several_groups: length(assigns.groups) > 1
      )

    ~H"""
    <span class="block text-muted first-letter:uppercase">
      <span :for={{group, group_index} <- Enum.with_index(@groups)}>
        {if group_index > 0, do: "and"} {if @has_several_groups and length(group) > 1, do: "either"}
        <span :for={{condition, index} <- Enum.with_index(group)}>
          {if index > 0, do: "or"}
          {String.downcase(@type_labels[condition.type])} {@operator_labels[condition.operator]}
          <span class={["text-text", condition.operator == "matches_regex" && "font-mono text-xs"]}>{condition_value_text(
            condition,
            @accounts
          )}</span>
        </span>
      </span>
    </span>
    """
  end

  attr :actions, :map, required: true
  attr :categories, :list, required: true

  defp changes(assigns) do
    {category_id, other_actions} = Map.pop(assigns.actions, :set_category_id)

    assigns =
      assign(assigns,
        category: Enum.find(assigns.categories, &(&1.id == category_id)),
        other_actions: other_actions
      )

    ~H"""
    <div class="flex flex-wrap items-center gap-x-4 gap-y-1">
      <span :if={@category} class="inline-flex items-center gap-2.5">
        <.category_icon name={@category.parent_name || @category.name} color={@category.color} />{@category.full_name}
      </span>
      <span :for={action <- @other_actions} class="text-muted">{describe_action(action)}</span>
    </div>
    """
  end

  defp rule_modal(assigns) do
    assigns =
      assign(assigns, has_one_condition: match?([[_]], assigns.editing.groups))

    ~H"""
    <.modal id="rule-modal" title={if @editing.id, do: "Edit rule", else: "New rule"} wide>
      <:subtitle>
        {case @match_count do
          nil -> "Fill in the conditions to see what matches"
          1 -> "Matches 1 transaction"
          count -> "Matches #{whole_number(count)} transactions"
        end}
      </:subtitle>
      <form id="rule-form" phx-change="change" phx-submit="save" class="space-y-5">
        <fieldset class="min-w-0 space-y-2">
          <legend class="mb-1 text-muted">When</legend>
          <div :for={{group, group_index} <- Enum.with_index(@editing.groups)} class="space-y-2">
            <div
              :for={{condition, index} <- Enum.with_index(group)}
              class="flex flex-wrap items-center gap-2"
            >
              <span
                :if={not @has_one_condition}
                class={[
                  "w-7 text-muted",
                  group_index + index == 0 && "max-sm:hidden",
                  "max-sm:w-full"
                ]}
              >{cond do
                index > 0 -> "or"
                group_index > 0 -> "and"
                true -> ""
              end}</span>
              <% field = "groups[#{group_index}][#{index}]" %>
              <select name={field <> "[type]"} aria-label="Field" class="field w-28">
                <option
                  :for={type <- RuleConditions.types()}
                  value={type}
                  selected={type == condition.type}
                >
                  {@type_labels[type]}
                </option>
              </select>
              <select name={field <> "[operator]"} aria-label="Comparison" class="field w-40">
                <option
                  :for={operator <- RuleConditions.operators(condition.type)}
                  value={operator}
                  selected={operator == condition.operator}
                >
                  {@operator_labels[operator]}
                </option>
              </select>
              <.condition_value condition={condition} name={field <> "[value]"} accounts={@accounts} />
              <button
                type="button"
                phx-click="add_alternative"
                phx-value-group={group_index}
                aria-label="Add an alternative to this condition"
                class={["button-link", index < length(group) - 1 && "invisible"]}
              >+ or</button>
              <button
                :if={not @has_one_condition}
                type="button"
                phx-click="remove_condition"
                phx-value-group={group_index}
                phx-value-index={index}
                aria-label="Remove condition"
                class="button-link px-1"
              >×</button>
            </div>
          </div>
          <button type="button" phx-click="add_condition" class="button-link">Add condition</button>
        </fieldset>
        <fieldset class="min-w-0 border-t border-line pt-3">
          <legend class="float-left mb-1 w-full text-muted">Then</legend>
          <div class="clear-both grid gap-3 sm:grid-cols-2">
            <label>
              <span class="text-muted">Set category to</span>
              <.category_select
                name="set_category_id"
                empty_label="Don't change"
                categories={@categories}
                selected={@editing.actions[:set_category_id]}
              />
            </label>
            <label>
              <span class="text-muted">Rename to</span>
              <input
                name="set_name"
                value={@editing.actions[:set_name]}
                placeholder="Don't change"
                class="field w-full"
              />
            </label>
            <label>
              <span class="text-muted">Set merchant to</span>
              <input
                name="set_merchant_name"
                value={@editing.actions[:set_merchant_name]}
                placeholder="Don't change"
                list="merchant-names"
                class="field w-full"
              />
              <datalist id="merchant-names">
                <option :for={name <- @merchant_names} value={name}></option>
              </datalist>
            </label>
            <label class="flex items-center gap-1.5 sm:col-start-1">
              <input
                type="checkbox"
                name="exclude"
                value="true"
                checked={Map.has_key?(@editing.actions, :exclude)}
              /> Exclude from reports
            </label>
            <label class="flex items-center gap-1.5">
              <input
                type="checkbox"
                name="spread_over_year"
                value="true"
                checked={Map.has_key?(@editing.actions, :spread_over_year)}
              /> Spread over the year
            </label>
          </div>
        </fieldset>
        <details
          id="rule-more-options"
          open={@editing.actions[:set_investment_activity_label] != nil}
          phx-mounted={JS.ignore_attributes("open")}
          class="border-t border-line pt-3"
        >
          <summary class="button-link">More options</summary>
          <div class="mt-3 grid gap-3 sm:grid-cols-3">
            <label>
              <span class="text-muted">Investment activity</span>
              <select name="set_investment_activity_label" class="field w-full">
                <option value="">Don't change</option>
                <option
                  :for={label <- Rules.activity_labels()}
                  value={label}
                  selected={label == @editing.actions[:set_investment_activity_label]}
                >
                  {label}
                </option>
              </select>
            </label>
            <label>
              <span class="text-muted">Place in the list</span>
              <input
                type="number"
                min="1"
                name="position"
                value={@editing.position}
                class="field w-full"
              />
            </label>
            <label>
              <span class="text-muted">Label</span>
              <input name="name" value={@editing.name} placeholder="Optional" class="field w-full" />
            </label>
          </div>
        </details>
        <.error_message message={@error} />
        <div class="flex items-center gap-2">
          <button
            :if={@editing.id}
            type="button"
            phx-click="delete"
            phx-value-id={@editing.id}
            data-confirm="Delete this rule?"
            class="button-link"
          >Delete</button>
          <button type="button" phx-click="close" class="button ml-auto">Cancel</button>
          <button class="button-primary">Save</button>
        </div>
      </form>
    </.modal>
    """
  end

  attr :condition, :map, required: true
  attr :name, :string, required: true
  attr :accounts, :list, required: true

  defp condition_value(%{condition: %{operator: operator}} = assigns)
       when operator in ["is_null", "is_not_null"] do
    ~H""
  end

  defp condition_value(%{condition: %{type: "transaction_type"}} = assigns) do
    ~H"""
    <select name={@name} aria-label="Value" class="field min-w-32 flex-1">
      <option
        :for={type <- ~w(expense income transfer)}
        value={type}
        selected={type == @condition.value}
      >
        {type}
      </option>
    </select>
    """
  end

  defp condition_value(%{condition: %{type: "transaction_account"}} = assigns) do
    ~H"""
    <select name={@name} aria-label="Value" class="field min-w-32 flex-1">
      <option :for={account <- @accounts} value={account.id} selected={account.id == @condition.value}>
        {account.name}
      </option>
    </select>
    """
  end

  defp condition_value(assigns) do
    ~H"""
    <input
      name={@name}
      value={@condition.value}
      aria-label="Value"
      phx-debounce="300"
      class="field min-w-32 flex-1"
    />
    """
  end
end
