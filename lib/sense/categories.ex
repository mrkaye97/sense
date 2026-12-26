defmodule Sense.Categories do
  @moduledoc "Categories have at most two levels. A subcategory has its parent's colour."

  alias Sense.Repo

  # These names have an icon, and `Sense.PlaidCategories` finds them.
  @starting_categories [
    {"Income", "#22c55e"},
    {"Food & Drink", "#f97316"},
    {"Groceries", "#407706"},
    {"Shopping", "#3b82f6"},
    {"Transportation", "#0ea5e9"},
    {"Travel", "#2563eb"},
    {"Entertainment", "#a855f7"},
    {"Healthcare", "#4da568"},
    {"Personal Care", "#14b8a6"},
    {"Home Improvement", "#d97706"},
    {"Mortgage / Rent", "#b45309"},
    {"Utilities", "#eab308"},
    {"Subscriptions", "#6366f1"},
    {"Insurance", "#0284c7"},
    {"Sports & Fitness", "#10b981"},
    {"Gifts & Donations", "#61c9ea"},
    {"Taxes", "#dc2626"},
    {"Services", "#7c3aed"},
    {"Fees", "#6b7280"},
    {"Savings & Investments", "#059669"},
    {"Investment Contributions", "#0d9488"}
  ]

  @doc "All categories, each parent followed by its subcategories."
  def list(user_id) do
    Repo.rows!(
      """
      select c.id::text, c.name, c.color, c.parent_id::text, parent.name as parent_name,
             concat_ws(' / ', parent.name, c.name) as full_name,
             (select count(*) from transactions t where t.category_id = c.id) as transaction_count
      from categories c
      left join categories parent on parent.id = c.parent_id
      where c.user_id = $1::text::uuid
      order by lower(coalesce(parent.name, c.name)), parent.id is not null, lower(c.name)
      """,
      [user_id]
    )
  end

  @doc "Whether each id is one of the user's categories. No category (nil) is always allowed."
  def all_allowed?(user_id, ids) do
    ids = ids |> Enum.reject(&is_nil/1) |> Enum.uniq()

    [%{count: count}] =
      Repo.rows!(
        "select count(*) from categories where user_id = $1::text::uuid and id::text = any($2)",
        [user_id, ids]
      )

    count == length(ids)
  end

  def create_starting_categories(user_id) do
    {names, colors} = Enum.unzip(@starting_categories)

    Repo.query!(
      """
      insert into categories (user_id, name, color)
      select $1::text::uuid, name, color from unnest($2::text[], $3::text[]) as row (name, color)
      """,
      [user_id, names, colors]
    )
  end

  @doc "Returns `{:ok, id}` or `{:error, message}`."
  def create(user_id, params) do
    save(user_id, params, nil, fn name, color, parent_id ->
      Repo.query(
        """
        insert into categories (user_id, name, color, parent_id, created_at, updated_at)
        values ($1::text::uuid, $2, $3, $4::text::uuid, now(), now())
        returning id::text
        """,
        [user_id, name, color, parent_id]
      )
    end)
    |> case do
      {:ok, %{rows: [[id]]}} -> {:ok, id}
      error -> error
    end
  end

  def update(user_id, id, params) do
    save(user_id, params, id, fn name, color, parent_id ->
      Repo.query(
        """
        update categories
        set name = case when id = $1::text::uuid then $2 else name end,
            parent_id = case when id = $1::text::uuid then $4::text::uuid else parent_id end,
            color = $3,
            updated_at = now()
        where id = $1::text::uuid or parent_id = $1::text::uuid
        """,
        [id, name, color, parent_id]
      )
    end)
  end

  @doc """
  Saves a top-level category, new when `id` is nil, so that it has exactly these
  subcategories: maps with an `:id`, empty for a new one, a `:name` and a `:move_to`,
  which is empty, "top_level" or another parent's id. What was in a subcategory that
  isn't listed moves to the category itself.
  """
  def save_with_subcategories(user_id, id, params, subcategories) do
    Repo.transact(fn ->
      with :ok <- delete_unlisted_subcategories(user_id, id, subcategories),
           {:ok, id} <- create_or_update(user_id, id || "", params) do
        each_until_error(subcategories, fn subcategory ->
          create_or_update(user_id, subcategory.id, %{
            "name" => subcategory.name,
            "color" => params["color"],
            "parent_id" => parent_after_move(subcategory.move_to, id)
          })
        end)
      end
      |> case do
        {:error, message} -> {:error, message}
        _ -> {:ok, nil}
      end
    end)
  end

  defp parent_after_move("", current_parent_id), do: current_parent_id
  defp parent_after_move("top_level", _current_parent_id), do: nil
  defp parent_after_move(new_parent_id, _current_parent_id), do: new_parent_id

  defp create_or_update(user_id, "", params), do: create(user_id, params)

  defp create_or_update(user_id, id, params) do
    with {:ok, _} <- update(user_id, id, params), do: {:ok, id}
  end

  defp delete_unlisted_subcategories(_user_id, nil, _subcategories), do: :ok

  defp delete_unlisted_subcategories(user_id, id, subcategories) do
    listed_ids = Enum.map(subcategories, & &1.id)

    user_id
    |> list()
    |> Enum.filter(&(&1.parent_id == id and &1.id not in listed_ids))
    |> each_until_error(&delete(user_id, &1.id, id))
  end

  defp each_until_error(items, run) do
    Enum.reduce_while(items, :ok, fn item, :ok ->
      case run.(item) do
        {:ok, _} -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  @doc """
  Deletes a category and moves its transactions, subcategories, budgets and rules
  to another one. Without another one, its transactions become uncategorized.
  """
  def delete(user_id, id, replacement_id) do
    Repo.transact(fn ->
      cond do
        not all_allowed?(user_id, [id, replacement_id]) ->
          {:error, "This category doesn't exist anymore."}

        replacement_id == id ->
          {:error, "Choose a different category."}

        replacement_id == nil and used_by_rule?(id) ->
          {:error, "A rule uses this category. Choose a category to move everything to."}

        true ->
          move_everything(id, replacement_id)
          Repo.query!("delete from categories where id = $1::text::uuid", [id])
          {:ok, nil}
      end
    end)
  end

  defp save(user_id, params, id, write) do
    name = String.trim(params["name"] || "")
    parent_id = if params["parent_id"] not in [nil, ""], do: params["parent_id"]
    categories = list(user_id)
    parent = parent_id && Enum.find(categories, &(&1.id == parent_id))
    color = if parent, do: parent.color, else: params["color"] || ""

    cond do
      name == "" ->
        {:error, "Enter a name."}

      not String.match?(color, ~r/\A#[0-9a-fA-F]{6}\z/) ->
        {:error, "Choose a colour."}

      parent_id != nil and parent == nil ->
        {:error, "This parent doesn't exist anymore."}

      parent != nil and (parent.parent_id != nil or parent.id == id) ->
        {:error, "Choose a parent that isn't a subcategory."}

      parent != nil and id != nil and Enum.any?(categories, &(&1.parent_id == id)) ->
        {:error, "A category with subcategories can't have a parent."}

      true ->
        case write.(name, color, parent_id) do
          {:ok, result} ->
            {:ok, result}

          {:error, %Postgrex.Error{postgres: %{code: :unique_violation}}} ->
            {:error, "This name is already used."}
        end
    end
  end

  defp used_by_rule?(id) do
    Repo.rows!(
      "select 1 as found from rules where actions ->> 'set_transaction_category' = $1",
      [id]
    ) != []
  end

  # A budget can already have an amount for the replacement. The two are added.
  defp move_everything(id, replacement_id) do
    if replacement_id do
      Repo.query!(
        """
        insert into budget_categories (budget_id, category_id, budgeted_spending, created_at, updated_at)
        select budget_id, $2::text::uuid, budgeted_spending, now(), now()
        from budget_categories where category_id = $1::text::uuid
        on conflict (budget_id, category_id) do update
        set budgeted_spending = budget_categories.budgeted_spending + excluded.budgeted_spending,
            updated_at = now()
        """,
        [id, replacement_id]
      )

      Repo.query!(
        """
        update rules
        set actions = jsonb_set(actions, '{set_transaction_category}', to_jsonb($2::text)),
            updated_at = now()
        where actions ->> 'set_transaction_category' = $1
        """,
        [id, replacement_id]
      )
    end

    Repo.query!("delete from budget_categories where category_id = $1::text::uuid", [id])

    Repo.query!(
      "update transactions set category_id = $2::text::uuid, updated_at = now() where category_id = $1::text::uuid",
      [id, replacement_id]
    )

    Repo.query!(
      """
      update categories c
      set parent_id = (
            select coalesce(r.parent_id, r.id) from categories r
            where r.id = $2::text::uuid and coalesce(r.parent_id, r.id) not in (c.id, $1::text::uuid)
          ),
          updated_at = now()
      where c.parent_id = $1::text::uuid
      """,
      [id, replacement_id]
    )
  end
end
