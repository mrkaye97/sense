defmodule SenseWeb.ApiTest do
  use SenseWeb.ConnCase, async: true

  alias Sense.{Repo, Today}

  setup %{conn: conn} do
    [user] =
      Repo.rows!(
        """
        insert into users (email, password_digest, timezone)
        values ('person@example.com', $1, 'America/New_York')
        returning id::text
        """,
        [Bcrypt.hash_pwd_salt("correct password")]
      )

    [card] =
      Repo.rows!(
        """
        insert into accounts (user_id, name, type, balance)
        values ($1::text::uuid, 'Card', 'CreditCard', 0)
        returning id::text
        """,
        [user.id]
      )

    [food] = insert_category(user.id, "Food", nil)
    [fruit] = insert_category(user.id, "Fruit", food.id)

    %{
      conn:
        conn
        |> put_req_header("accept", "application/json")
        |> put_req_header("content-type", "application/json"),
      today: Today.date(user.id),
      card: card.id,
      food: food.id,
      fruit: fruit.id
    }
  end

  test "the Sure app can sign in, and add, edit, split and report on transactions", context do
    %{conn: conn, today: today, card: card, food: food, fruit: fruit} = context

    assert conn |> get("/api/v1/accounts") |> json_response(401)
    sign_in = %{email: "person@example.com", password: "wrong", device: %{}}
    assert %{"error" => _} = conn |> post("/api/v1/auth/login", sign_in) |> json_response(401)

    signed_in =
      conn
      |> post("/api/v1/auth/login", %{sign_in | password: "correct password"})
      |> json_response(200)

    assert %{"user" => %{"email" => "person@example.com"}, "token_type" => "Bearer"} = signed_in
    refresh = %{refresh_token: signed_in["refresh_token"]}
    tokens = conn |> post("/api/v1/auth/refresh", refresh) |> json_response(200)

    with_refresh_token =
      put_req_header(conn, "authorization", "Bearer #{tokens["refresh_token"]}")

    assert with_refresh_token |> get("/api/v1/accounts") |> json_response(401)
    conn = put_req_header(conn, "authorization", "Bearer #{tokens["access_token"]}")

    new = %{
      account_id: card,
      name: "Market",
      date: Date.to_iso8601(today),
      amount: "1200.5",
      currency: "USD",
      nature: "expense",
      category_id: fruit,
      external_id: "from the phone",
      source: "sure_mobile"
    }

    created =
      conn |> post("/api/v1/transactions", %{transaction: new}) |> json_response(201)

    # The app sends it again when it didn't get the first answer.
    repeated =
      conn |> post("/api/v1/transactions", %{transaction: new}) |> json_response(201)

    assert repeated["id"] == created["id"]

    assert %{
             "amount" => "$1,200.50",
             "classification" => "expense",
             "account" => %{"id" => ^card},
             "category" => %{"id" => ^fruit}
           } = created

    refund = %{new | name: "Refund", amount: "20", nature: "income", external_id: "second"}

    assert %{"amount" => "-$20.00", "classification" => "income"} =
             conn |> post("/api/v1/transactions", %{transaction: refund}) |> json_response(201)

    assert %{"accounts" => [%{"account_type" => "credit_card", "balance_cents" => 118_050}]} =
             conn |> get("/api/v1/accounts") |> json_response(200)

    assert %{"net_worth" => %{"formatted" => "-$1,180.50"}} =
             conn |> get("/api/v1/balance_sheet") |> json_response(200)

    assert %{"balances" => [%{"balance" => "$1,180.50"} | _]} =
             conn |> get("/api/v1/balances?account_id=#{card}&per_page=30") |> json_response(200)

    path = "/api/v1/transactions/#{created["id"]}"

    assert %{"name" => "Big market", "notes" => "for the party"} =
             conn
             |> patch(path, %{transaction: %{name: "Big market", notes: "for the party"}})
             |> json_response(200)

    # The Swift app sends every field, with the amount as a positive number.
    edit = %{name: "Big market", amount: 1200.5, nature: "expense", date: today, notes: ""}

    assert %{"signed_amount_cents" => -120_050, "notes" => nil, "category" => %{"id" => ^fruit}} =
             conn |> patch(path, Jason.encode!(%{transaction: edit})) |> json_response(200)

    assert %{"message" => "Transaction is not split"} =
             conn |> get(path <> "/split") |> json_response(404)

    rows = [
      %{name: "Apples", amount: "1000.5", category_id: fruit},
      %{name: "Bread", amount: "200", category_id: food}
    ]

    assert %{"amount_decimal" => "1200.5", "children" => [%{"id" => part_id}, _]} =
             conn |> post(path <> "/split", %{split: %{splits: rows}}) |> json_response(200)

    assert %{"transaction_id" => original_id} =
             conn |> get("/api/v1/transactions/#{part_id}/split") |> json_response(200)

    assert original_id == created["id"]

    assert %{"pagination" => %{"total_count" => 3, "total_pages" => 3}, "transactions" => [_]} =
             conn
             |> get("/api/v1/transactions?per_page=1&category_ids[]=#{food}")
             |> json_response(200)

    cash_flow =
      conn
      |> get("/api/v1/cash_flow?view=sankey&start_date=#{today}&end_date=#{today}")
      |> json_response(200)

    assert %{"income" => "0", "spending" => "1180.5"} = cash_flow["sankey"]
    names = Enum.map(cash_flow["sankey"]["nodes"], & &1["name"])

    links =
      for link <- cash_flow["sankey"]["links"],
          do: {Enum.at(names, link["source"]), Enum.at(names, link["target"])}

    assert Enum.sort(links) == [
             {"Cash Flow", "Food"},
             {"Deficit", "Cash Flow"},
             {"Food", "Fruit"}
           ]

    # The Swift app refuses daily totals that go down, like after the refund.
    month = Date.beginning_of_month(today)
    summary = conn |> get("/api/v1/cash_flow?month=#{month}") |> json_response(200)
    assert summary["spending"] == "1180.5"
    assert summary["spending_comparison"]["current_total"] == "1180.5"
    amounts = Enum.map(summary["spending_comparison"]["current"], &Decimal.new(&1["amount"]))
    assert length(amounts) == today.day
    assert amounts == Enum.sort(amounts, Decimal)

    assert conn |> delete(path <> "/split") |> response(204)
    assert conn |> delete(path) |> response(204)
    assert %{"error" => "not_found"} = conn |> delete(path) |> json_response(404)

    Repo.query!("update users set password_digest = 'changed'")
    assert conn |> get("/api/v1/accounts") |> json_response(401)
    assert conn |> recycle() |> post("/api/v1/auth/refresh", refresh) |> json_response(401)
  end

  defp insert_category(user_id, name, parent_id) do
    Repo.rows!(
      """
      insert into categories (user_id, name, parent_id)
      values ($1::text::uuid, $2, $3::text::uuid)
      returning id::text
      """,
      [user_id, name, parent_id]
    )
  end
end
