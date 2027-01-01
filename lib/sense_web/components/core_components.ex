defmodule SenseWeb.CoreComponents do
  use Phoenix.Component

  alias Phoenix.LiveView.JS

  import SenseWeb.CategoryIcon
  import SenseWeb.Format

  alias Sense.Budgets

  attr :title, :string, required: true
  slot :inner_block, doc: "shown right after the title"
  slot :actions

  def page_header(assigns) do
    ~H"""
    <header class="mb-4 flex flex-wrap items-center gap-x-3 gap-y-2">
      <h1 class="text-2xl font-medium">{@title}</h1>
      {render_slot(@inner_block)}
      <div :if={@actions != []} class="ml-auto flex max-w-full items-center gap-2">
        {render_slot(@actions)}
      </div>
    </header>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :options, :list, required: true, doc: "from `SenseWeb.DateRange.options/3`"
  attr :selected, Date, required: true, doc: "the first day"

  @doc "Sends \"choose_first_day\" with the chosen range's first day as `from`."
  def date_range_select(assigns) do
    ~H"""
    <form id={@id} phx-change="choose_first_day">
      <select name="from" aria-label={@label} class="field w-42">
        <%= for {year, ranges} <- @options do %>
          <option
            :for={{first_day, label} <- ranges}
            :if={length(ranges) == 1}
            value={first_day}
            selected={first_day == to_string(@selected)}
          >
            {label}
          </option>
          <optgroup :if={length(ranges) > 1} label={year} class="bg-raised">
            <option
              :for={{first_day, label} <- ranges}
              value={first_day}
              selected={first_day == to_string(@selected)}
            >
              {label}
            </option>
          </optgroup>
        <% end %>
      </select>
    </form>
    """
  end

  attr :label, :string, required: true
  attr :value, :any, required: true, doc: "text or markup"
  attr :class, :any, default: nil, doc: "for the value"
  slot :inner_block, doc: "a note under the value"

  def figure(assigns) do
    ~H"""
    <div>
      <dt class="text-muted first-letter:uppercase">{@label}</dt>
      <dd class={["text-2xl", @class]}>{@value}</dd>
      <dd :if={@inner_block != []} class="text-muted">{render_slot(@inner_block)}</dd>
    </div>
    """
  end

  attr :category, :map,
    required: true,
    doc: "a category of `Sense.Budgets.get/2` or `list_yearly/2`"

  attr :mark, :any,
    default: nil,
    doc: "a percentage to mark, such as how much of the year has passed"

  def budget_bar(assigns) do
    is_over = Decimal.negative?(assigns.category.left)

    assigns =
      assign(assigns,
        is_over: is_over,
        filled: if(is_over, do: 100, else: Budgets.percent_used(assigns.category))
      )

    ~H"""
    <div class="relative">
      <div class="h-1.5 overflow-hidden rounded-full bg-line">
        <div
          class={["h-full", if(@is_over, do: "bg-negative", else: "bg-faint")]}
          style={"width: #{@filled}%"}
        >
        </div>
      </div>
      <span :if={@mark} class="absolute -inset-y-1 w-0.5 bg-muted" style={"left: #{@mark}%"}></span>
    </div>
    """
  end

  attr :title, :string, required: true
  attr :class, :string, default: nil
  slot :actions
  slot :inner_block, required: true

  def section(assigns) do
    ~H"""
    <section class={@class}>
      <header class="mb-2 flex items-baseline justify-between gap-4">
        <h2 class="text-base font-medium">{@title}</h2>
        {render_slot(@actions)}
      </header>
      {render_slot(@inner_block)}
    </section>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :target, :any, default: nil, doc: "what handles \"close\", or nil for the page"
  attr :wide, :boolean, default: false
  slot :icon
  slot :subtitle
  slot :inner_block, required: true

  def modal(assigns) do
    ~H"""
    <dialog
      id={@id}
      aria-labelledby={"#{@id}-title"}
      phx-hook=".Modal"
      phx-mounted={JS.ignore_attributes("open")}
      class={[
        "mx-auto mt-[min(6rem,8vh)] max-h-[84vh] w-[calc(100%-2rem)] overflow-y-auto rounded-xl border border-line bg-raised text-text backdrop:bg-black/60",
        if(@wide, do: "max-w-160", else: "max-w-120")
      ]}
    >
      <div class="p-6 pt-5">
        <header class="mb-4 flex items-start gap-3">
          {render_slot(@icon)}
          <div class="min-w-0 flex-1">
            <h2 id={"#{@id}-title"} class="truncate text-base font-medium" title={@title}>
              {@title}
            </h2>
            <p :if={@subtitle != []} class="text-muted">{render_slot(@subtitle)}</p>
          </div>
          <button
            type="button"
            phx-click="close"
            phx-target={@target}
            data-close
            aria-label="Close"
            class="button-link -mt-1 -mr-2 size-8 shrink-0 text-xl"
          >×</button>
        </header>
        {render_slot(@inner_block)}
      </div>
      <script :type={Phoenix.LiveView.ColocatedHook} name=".Modal">
        export default {
          mounted() {
            this.opener = document.activeElement
            let hasUnsavedChanges = false
            this.el.addEventListener("input", event => {
              if (event.target.type !== "search") hasUnsavedChanges = true
            })
            this.el.addEventListener("submit", () => hasUnsavedChanges = false)
            const close = () => {
              const button = this.el.querySelector("[data-close]")
              if (hasUnsavedChanges) {
                button.dataset.confirm = "Discard your changes?"
                button.dataset.confirmButton = "Discard"
              }
              button.click()
            }
            this.el.addEventListener("cancel", event => {
              event.preventDefault()
              close()
            })
            this.el.addEventListener("mousedown", event => {
              if (event.target === this.el) close()
            })
            this.el.showModal()
          },
          destroyed() {
            this.opener.focus()
          }
        }
      </script>
    </dialog>
    """
  end

  attr :selected, :string, required: true
  attr :path_for, :any, required: true, doc: "a function from a period key to a path"

  def period_links(assigns) do
    ~H"""
    <nav aria-label="Period" class="flex gap-3.5 text-xs">
      <.link
        :for={{key, label} <- SenseWeb.Period.labels()}
        patch={@path_for.(key)}
        aria-current={key == @selected && "true"}
        class="py-1 text-muted hover:text-text aria-[current=true]:text-text"
      >{label}</.link>
    </nav>
    """
  end

  attr :title, :string, required: true
  attr :class, :string, default: "left-1/2 -translate-x-1/2"
  attr :rows, :list, required: true, doc: "`{swatch class or nil, label, value}`"

  @doc "Shows while the pointer or keyboard focus is in the surrounding `group relative`."
  def bar_tooltip(assigns) do
    ~H"""
    <div
      class={[
        "pointer-events-none absolute bottom-full z-10 mb-1 hidden rounded-md border border-edge bg-raised px-3 py-2 text-left text-xs whitespace-nowrap shadow-lg shadow-black/30 group-hover:block group-has-focus-visible:block",
        @class
      ]}
      aria-hidden="true"
    >
      <p class="mb-1 text-muted">{@title}</p>
      <div class="grid grid-cols-[auto_auto_auto] items-center gap-x-2 gap-y-0.5">
        <%= for {swatch, label, value} <- @rows do %>
          <span class={["size-2.5 rounded-xs", swatch]}></span>
          <span>{label}</span>
          <span class="pl-2 text-right">{value}</span>
        <% end %>
      </div>
    </div>
    """
  end

  attr :entries, :list, required: true
  attr :show_account, :boolean, default: false
  attr :selected_ids, :any, default: nil, doc: "a MapSet, to show a checkbox on every row"

  def entries_table(assigns) do
    ~H"""
    <p :if={@entries == []} class="py-6 text-center text-muted">No transactions found.</p>
    <table :if={@entries != []} class="w-full table-fixed">
      <thead>
        <tr class="text-left text-muted">
          <th :if={@selected_ids} class="w-7 pb-1">
            <input
              type="checkbox"
              id="select-page"
              checked={Enum.all?(@entries, &(&1.id in @selected_ids))}
              phx-click="toggle_page"
              aria-label="Select all on this page"
            />
          </th>
          <th class="hidden w-26 pb-1 font-normal sm:table-cell">Date</th>
          <th class="pb-1 font-normal">Name</th>
          <th class="hidden w-56 pb-1 font-normal sm:table-cell">Category</th>
          <th :if={@show_account} class="hidden w-48 pb-1 font-normal md:table-cell">Account</th>
          <th class="w-28 pb-1 text-right font-normal">Amount</th>
        </tr>
      </thead>
      <tbody>
        <tr
          :for={entry <- @entries}
          class={[
            "h-10.5",
            entry.type == "Transaction" && "clickable-row",
            @selected_ids && entry.id in @selected_ids && "bg-raised",
            entry.excluded && "text-muted"
          ]}
        >
          <td :if={@selected_ids} class="w-7 py-1.5">
            <input
              type="checkbox"
              id={"select-#{entry.id}"}
              checked={entry.id in @selected_ids}
              phx-click="toggle_selected"
              phx-value-id={entry.id}
              aria-label={"Select #{entry.name}"}
              class="relative z-1"
            />
          </td>
          <td class="hidden w-26 py-1.5 whitespace-nowrap text-muted sm:table-cell">
            {short_date(entry.date)}
          </td>
          <td class="py-1.5 pr-3" title={entry.name}>
            <div class="flex items-baseline gap-2">
              <button
                :if={entry.type == "Transaction"}
                type="button"
                phx-click="edit_transaction"
                phx-value-id={entry.id}
                class="row-link truncate"
              >{entry.short_name}</button>
              <span :if={entry.type != "Transaction"} class="truncate">{entry.name}</span>
              <span :for={note <- entry_notes(entry)} class="shrink-0 text-xs text-muted">{note}</span>
            </div>
            <p class="truncate text-xs text-muted sm:hidden">
              {[short_date(entry.date), entry_category(entry)]
              |> Enum.filter(& &1)
              |> Enum.join(" · ")}
            </p>
          </td>
          <td class="hidden py-1.5 pr-3 whitespace-nowrap sm:table-cell">
            <.category name={entry_category(entry)} color={entry.category_color} />
          </td>
          <td :if={@show_account} class="hidden truncate py-1.5 pr-3 md:table-cell">
            <.link
              navigate={"/accounts/#{entry.account_id}"}
              class="relative z-1 text-muted hover:text-text"
            >{entry.account_name}</.link>
          </td>
          <td class={[
            "w-28 py-1.5 text-right",
            money_in?(entry) && !entry.excluded && "text-positive"
          ]}>
            {entry_amount(entry)}
          </td>
        </tr>
      </tbody>
    </table>
    """
  end

  attr :name, :string, required: true
  attr :color, :string, required: true

  def category(assigns) do
    ~H"""
    <span :if={@name} class="inline-flex max-w-full items-center gap-2.5">
      <.category_icon name={@name} color={@color} />
      <span class="overflow-hidden text-ellipsis" title={@name}>{@name}</span>
    </span>
    """
  end

  attr :message, :string, required: true

  def error_message(assigns) do
    ~H"""
    <p :if={@message} role="alert" class="text-negative">{@message}</p>
    """
  end

  attr :name, :string, required: true
  attr :categories, :list, required: true
  attr :selected, :string, default: nil
  attr :empty_label, :string, default: "Uncategorized"
  attr :label, :string, default: "Category"
  attr :rest, :global, include: ~w(disabled required form)

  def category_select(assigns) do
    ~H"""
    <select name={@name} aria-label={@label} class="field w-full" {@rest}>
      <option value="">{@empty_label}</option>
      <option
        :for={category <- @categories}
        value={category.id}
        selected={category.id == @selected}
      >
        {category.full_name}
      </option>
    </select>
    """
  end

  attr :page, :integer, required: true
  attr :has_next_page, :boolean, required: true
  attr :path_for, :any, required: true, doc: "a function from a page number to a path"

  def page_links(assigns) do
    ~H"""
    <nav
      :if={@page > 1 or @has_next_page}
      aria-label="Pages"
      class="mt-4 flex justify-between"
    >
      <span><.link :if={@page > 1} patch={@path_for.(@page - 1)} class="accent-link">← Newer</.link></span>
      <span class="text-muted">Page {@page}</span>
      <span><.link :if={@has_next_page} patch={@path_for.(@page + 1)} class="accent-link">Older →</.link></span>
    </nav>
    """
  end

  defp entry_category(%{category_name: nil, kind: kind})
       when kind in ~w(funds_movement cc_payment),
       do: "Transfer"

  defp entry_category(entry), do: entry.category_name

  defp entry_notes(%{type: "Trade"}), do: ["trade"]
  defp entry_notes(%{type: "Valuation"}), do: ["balance set"]

  defp entry_notes(entry) do
    kind =
      case entry.kind do
        "funds_movement" -> nil
        "cc_payment" -> nil
        "investment_contribution" -> "contribution"
        "one_time" -> "one-time"
        "standard" -> nil
      end

    Enum.reject(
      [
        kind,
        entry.repaid_purchase_id && "repayment",
        entry.pending && "pending",
        entry.excluded && "excluded"
      ],
      &(&1 in [nil, false])
    )
  end

  # A valuation's amount is a balance. Every other amount is positive when
  # money leaves the account.
  defp entry_amount(%{type: "Valuation"} = entry), do: money(entry.amount)
  defp entry_amount(entry), do: entry.amount |> Decimal.negate() |> signed_money()

  defp money_in?(entry), do: entry.type != "Valuation" and Decimal.negative?(entry.amount)
end
