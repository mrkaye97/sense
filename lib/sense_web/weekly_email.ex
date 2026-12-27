defmodule SenseWeb.WeeklyEmail do
  @moduledoc """
  Emails each person who asked for it a summary of their week. The scheduled job adds
  one job for each of them, so that one failure doesn't hold up or repeat the others.
  """
  use SenseWeb, :html

  use Oban.Worker,
    queue: :sync,
    max_attempts: 5,
    unique: [period: 24 * 60 * 60, fields: [:worker, :args]]

  alias Sense.{Mailer, SignIn, WeeklySummary}

  @impl Oban.Worker
  def perform(%{args: %{"user_id" => user_id}}), do: send_to(user_id)

  def perform(_job) do
    if Mailer.from_address() do
      for user_id <- WeeklySummary.list_user_ids_with_email(),
          do: {:ok, _} = %{user_id: user_id} |> __MODULE__.new() |> Oban.insert()
    end

    :ok
  end

  def send_to(user_id) do
    html =
      %{summary: WeeklySummary.get(user_id)} |> content() |> Phoenix.HTML.Safe.to_iodata()

    email =
      Swoosh.Email.new(
        from: {"Sense", Mailer.from_address()},
        to: SignIn.user(user_id).email,
        subject: "Your week in Sense"
      )

    with {:ok, _} <-
           email |> Swoosh.Email.html_body(IO.iodata_to_binary(html)) |> Mailer.deliver(),
         do: :ok
  end

  attr :summary, :map, required: true

  defp content(assigns) do
    ~H"""
    <div style="max-width: 34rem; font: 16px/1.5 sans-serif; color: #1c2b2e">
      <p style="margin: 0; color: #5b6b6e">
        {day_and_month(@summary.from)} – {day_and_month(@summary.to)}
      </p>
      <p style="margin: 0 0 1.5rem">
        You spent <strong style="font-size: 20px">{money(@summary.spent)}</strong>, compared with {money(
          @summary.previously_spent
        )} the week before.
      </p>

      <.part :if={@summary.banks_not_syncing != []} title="Banks that aren't syncing">
        <li :for={bank <- @summary.banks_not_syncing}>
          {bank.name}: {if bank.status == "requires_update",
            do: "sign in again",
            else: "last synced #{day_and_month(bank.updated_at)}"}
        </li>
        <:link_to href={url(~p"/accounts")}>Open accounts</:link_to>
      </.part>

      <.part :if={@summary.maturing != []} title="Maturing in the next 30 days">
        <li :for={holding <- @summary.maturing}>
          {holding.ticker}: {money(holding.amount)} on {day_and_month(holding.maturity_date)}
        </li>
        <:link_to href={url(~p"/investments")}>Open investments</:link_to>
      </.part>

      <.part :if={@summary.warnings != []} title="Worth checking">
        <li :for={warning <- @summary.warnings}>
          {warning.transaction.short_name}: {warning_text(warning)}
        </li>
        <:link_to href={url(~p"/")}>Open the dashboard</:link_to>
      </.part>

      <.part
        :if={@summary.without_category_count + @summary.to_confirm_count > 0}
        title="To review"
      >
        <li :if={@summary.without_category_count > 0}>
          {@summary.without_category_count} without a category
        </li>
        <li :if={@summary.to_confirm_count > 0}>
          {@summary.to_confirm_count} categorized automatically
        </li>
        <:link_to href={url(~p"/")}>Review them</:link_to>
      </.part>

      <p style="color: #5b6b6e; font-size: 13px">
        <a href={url(~p"/settings")} style="color: #5b6b6e">Stop these emails</a>
      </p>
    </div>
    """
  end

  attr :title, :string, required: true
  slot :inner_block, required: true

  slot :link_to, required: true do
    attr :href, :string, required: true
  end

  defp part(assigns) do
    ~H"""
    <h2 style="margin: 0; font-size: 16px">{@title}</h2>
    <ul style="margin: 0.25rem 0; padding-left: 1.25rem">{render_slot(@inner_block)}</ul>
    <p :for={link <- @link_to} style="margin: 0 0 1.5rem">
      <a href={link.href} style="color: #3f6b2f">{render_slot(link)}</a>
    </p>
    """
  end
end
