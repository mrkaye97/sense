defmodule SenseWeb.AppTest do
  use SenseWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Swoosh.TestAssertions

  alias Sense.{
    Categories,
    Investments,
    ManualAccounts,
    Repo,
    Retirement,
    Rules,
    Splits,
    TransactionEditing,
    Transfers
  }

  setup do
    Repo.query!(
      """
      insert into users (email, password_digest, timezone)
      values ('person@example.com', $1, 'America/New_York')
      """,
      [Bcrypt.hash_pwd_salt("correct password")]
    )

    [groceries] =
      Repo.rows!(
        "insert into categories (user_id, name) select id, 'Groceries' from users returning id"
      )

    checking = insert_account("Checking", "Depository", 1000)
    card = insert_account("Card", "CreditCard", 300)

    insert_transaction(checking, "Paycheck", -500, "standard", nil)
    insert_transaction(card, "Corner shop", 80, "standard", groceries.id)
    insert_transaction(card, "Corner shop refund", -30, "standard", groceries.id)
    insert_transaction(checking, "Card payment", 200, "cc_payment", nil)

    %{checking: checking, card: card, groceries: groceries.id}
  end

  test "signing in shows net worth, spending, transactions and an account", %{
    conn: conn,
    checking: checking
  } do
    assert {:error, {:redirect, %{to: "/sign-in"}}} = live(conn, ~p"/")

    rejected = post(conn, ~p"/sign-in", email: "person@example.com", password: "wrong")
    assert html_response(rejected, 422) =~ "Invalid email or password."

    conn = post(conn, ~p"/sign-in", email: " Person@Example.com ", password: "correct password")
    assert redirected_to(conn) == "/"

    Repo.query!("update accounts set subtype = 'checking' where id = $1", [checking])
    insert_account("Savings", "Depository", 50)

    # Every page load makes the sign-in last longer.
    assert %{max_age: seconds} = get(conn, ~p"/").resp_cookies["_sense_key"]
    assert seconds > 90 * 24 * 60 * 60

    {:ok, dashboard, html} = live(conn, ~p"/")
    assert html =~ "$750.00"
    # Net cash leaves out the savings.
    assert dashboard |> element("dl") |> render() =~ "$700.00"
    # Groceries are net of the refund, and the card payment isn't spending.
    assert html =~ "$50.00"
    refute html =~ "$280.00"
    # The refund isn't income.
    assert html =~ "income: $500.00"
    assert html =~ "expenses: $50.00"

    {:ok, transactions, _html} = live(conn, ~p"/transactions")
    assert render(transactions) =~ "4 transactions · $530.00 in · $80.00 out"

    transactions |> form("#transaction-filters", %{search: "SHOP"}) |> render_change()
    assert_patch(transactions, ~p"/transactions?search=SHOP")
    assert render(transactions) =~ "2 transactions · $30.00 in · $80.00 out"

    exported = conn |> get(~p"/transactions/export?smallest_amount=30&largest_amount=80")
    assert [_header, _, _] = exported |> response(200) |> String.split("\n", trim: true)
    assert response(exported, 200) =~ ",Corner shop,,-80,Groceries,Card,,no"
    assert build_conn() |> get(~p"/transactions/export") |> redirected_to() == "/sign-in"

    {:ok, _account, html} = live(conn, ~p"/accounts/#{checking}")
    assert html =~ "Paycheck"
    refute html =~ "Corner shop"
  end

  test "a category is compared with the same dates a year earlier, with its subcategories", %{
    conn: conn,
    card: card,
    groceries: groceries
  } do
    Repo.query!(
      "insert into categories (user_id, name, parent_id) select user_id, 'Bakery', id from categories"
    )

    [bakery] = Repo.rows!("select id from categories where name = 'Bakery'")
    insert_transaction(card, "Croissants", 25, "standard", bakery.id)
    insert_transaction(card, "Bread last year", 60, "standard", bakery.id)

    Repo.query!(
      "update transactions set date = date - interval '1 year' where name = 'Bread last year'"
    )

    conn = post(conn, ~p"/sign-in", email: "person@example.com", password: "correct password")

    {:ok, page, _html} = live(conn, ~p"/categories/#{groceries}?by=month&compare=last_year")
    assert has_element?(page, "#comparison", "$75.00")
    assert has_element?(page, "#comparison", "$60.00")
    assert has_element?(page, "#comparison", "$15.00 more")

    page |> form("#category", %{category_id: bakery.id}) |> render_change()
    assert has_element?(page, "#comparison", "$25.00")
    assert has_element?(page, "#comparison", "$35.00 less")
  end

  test "the spending page nets refunds and leaves out card payments and income", %{
    conn: conn,
    groceries: groceries
  } do
    conn = post(conn, ~p"/sign-in", email: "person@example.com", password: "correct password")

    {:ok, page, _html} = live(conn, ~p"/spending?by=month&compare=last_year")
    assert has_element?(page, "#comparison", "$50.00")
    assert has_element?(page, "a[href*='#{groceries}'][href*='compare=last_year']", "Groceries")
    assert has_element?(page, "button", "Corner shop")
    refute has_element?(page, "button", "Card payment")
    refute has_element?(page, "button", "Paycheck")
  end

  test "merchants are shown without the bank's text, add up, and lead to their transactions", %{
    conn: conn,
    card: card,
    groceries: groceries
  } do
    for {name, amount} <- [
          {"Farm Stand - SQ *FARM 01", 20},
          {"Farm Stand - FARM.COM", 15},
          {"KIOSK 7", 5}
        ],
        do: insert_transaction(card, name, amount, "standard", groceries)

    Repo.query!("update transactions set merchant_name = 'Farm Stand' where name like 'Farm%'")

    [%{id: user_id}] = Repo.rows!("select id from users")

    {:ok, _} =
      Rules.save(user_id, %{
        id: nil,
        name: nil,
        position: 1,
        groups: [[%{type: "transaction_name", operator: "like", value: "KIOSK"}]],
        actions: %{set_merchant_name: "Farm Stand"}
      })

    Rules.run(user_id)
    conn = post(conn, ~p"/sign-in", email: "person@example.com", password: "correct password")

    {:ok, page, _html} = live(conn, ~p"/spending?by=month")
    assert page |> element("#top-merchants li", "Farm Stand") |> render() =~ "$40.00"

    {:ok, transactions, _html} =
      page |> element("#top-merchants a", "Farm Stand") |> render_click() |> follow_redirect(conn)

    assert render(transactions) =~ "3 transactions · $0.00 in · $40.00 out"
    refute has_element?(transactions, "td button", "KIOSK")
    refute has_element?(transactions, "td button", "FARM.COM")
  end

  test "a repayment lowers spending on the date and in the category of the purchase it's linked to",
       %{conn: conn, card: card, checking: checking, groceries: groceries} do
    insert_transaction(card, "Big dinner", 100, "standard", groceries, 60)
    insert_transaction(checking, "Venmo", -80, "standard", nil)

    [%{day: day}] =
      Repo.rows!("select date::text as day from transactions where name = 'Big dinner'")

    conn = post(conn, ~p"/sign-in", email: "person@example.com", password: "correct password")
    {:ok, page, _html} = live(conn, ~p"/transactions?search=Venmo")
    page |> element("td button", "Venmo") |> render_click()
    page |> element("button", "Link to a purchase") |> render_click()
    page |> form("#purchase-search", %{search: "dinner"}) |> render_change()
    page |> element("#possible-purchases button") |> render_click()
    assert has_element?(page, "#transaction-modal", "Pays back")
    assert has_element?(page, "tr", "Groceries")

    {:ok, category, _html} =
      live(conn, ~p"/categories/#{groceries}?by=month&from=#{day}")

    assert has_element?(category, "#comparison", "$20.00")

    {:ok, income, _html} = live(conn, ~p"/income?by=month")
    refute has_element?(income, "td", "Venmo")
  end

  test "the weekly email goes to people who asked for it", %{conn: conn, card: card} do
    insert_transaction(card, "Bike shop", 45, "standard", nil, 2)

    send_scheduled = fn ->
      :ok = SenseWeb.WeeklyEmail.perform(%Oban.Job{args: %{}})
      Oban.drain_queue(queue: :sync)
    end

    send_scheduled.()
    assert_no_email_sent()

    conn = post(conn, ~p"/sign-in", email: "person@example.com", password: "correct password")
    {:ok, settings, _html} = live(conn, ~p"/settings")
    settings |> element("#weekly-email") |> render_click()
    send_scheduled.()

    assert_email_sent(fn email ->
      assert [{_, "person@example.com"}] = email.to
      assert email.html_body =~ "$45.00"
      assert email.html_body =~ "without a category"
    end)
  end

  test "a new password, from an emailed link or in Settings, signs out other sessions", %{
    conn: conn
  } do
    sign_in = &post(conn, ~p"/sign-in", email: "person@example.com", password: &1)
    old_session = sign_in.("correct password")
    session_without_version = init_test_session(conn, user_id: get_session(old_session, :user_id))
    assert {:ok, _page, _html} = live(session_without_version, ~p"/settings")

    post(conn, ~p"/forgot-password", email: "nobody@example.com")
    Oban.drain_queue(queue: :email)
    assert_no_email_sent()

    post(conn, ~p"/forgot-password", email: " Person@Example.com")
    Oban.drain_queue(queue: :email)
    assert_received {:email, %{to: [{_, "person@example.com"}], html_body: html}}
    [_, token] = Regex.run(~r/reset-password\?token=([^"]+)/, html)

    assert conn |> get("/reset-password?token=#{token}") |> html_response(200) =~ "Choose a new"
    reset = &post(conn, ~p"/reset-password", token: token, password: &1)
    assert "short" |> reset.() |> html_response(422) =~ "at least 12"
    new_session = reset.("a brand new password")
    assert {:ok, _page, _html} = live(new_session, ~p"/settings")
    assert html_response(reset.("yet another password"), 404)

    assert {:error, {:redirect, %{to: "/sign-in"}}} = live(old_session, ~p"/")
    assert {:error, {:redirect, %{to: "/sign-in"}}} = live(session_without_version, ~p"/")
    assert old_session |> get(~p"/transactions/export") |> redirected_to() == "/sign-in"
    assert html_response(sign_in.("correct password"), 422)

    change = &post(new_session, ~p"/settings/password", current_password: &1, password: &2)
    {:ok, _page, html} = "wrong" |> change.("the third password") |> live(~p"/settings")
    assert html =~ "current password is wrong"
    changed = change.("a brand new password", "the third password")
    assert {:ok, _page, _html} = live(changed, ~p"/settings")
    assert {:error, {:redirect, _}} = live(new_session, ~p"/settings")
  end

  test "a card's credits are compared with its fee for each membership year", %{
    conn: conn,
    card: card
  } do
    for {name, amount, days_ago} <- [
          {"MEMBERSHIP FEE", 95, 400},
          {"Hotel Credit", -60, 390},
          {"HOTEL CREDIT", -50, 380},
          {"RENEWAL MEMBERSHIP FEE", 95, 35},
          {"Uber - Hotel Credit", -10, 35},
          {"Jacket returned", -500, 20}
        ],
        do: insert_transaction(card, name, amount, "standard", nil, days_ago)

    conn = post(conn, ~p"/sign-in", email: "person@example.com", password: "correct password")
    {:ok, page, _html} = live(conn, ~p"/accounts/#{card}")

    assert page |> element("#card-credits tbody") |> render() =~ ~r/\$110\.00.*\$10\.00/s
    assert page |> element("#card-credits tfoot") |> render() =~ ~r/\+\$15\.00.*−\$85\.00/s
    refute has_element?(page, "#card-credits", "$500.00")
  end

  test "a card's rewards follow its rates up to a yearly limit, and redeeming them isn't counted again",
       %{conn: conn, card: card, groceries: groceries} do
    Repo.query!("delete from transactions where account_id = $1", [card])

    for {name, amount, category_id} <- [
          {"Supermarket", 150, groceries},
          {"Supermarket returned", -20, groceries},
          {"Air France", 100, nil},
          {"Sashimi bar", 100, nil},
          {"FOREIGN TRANSACTION FEE", 1000, nil},
          {"YOUR CASH REWARD/REFUND IS", -70, nil}
        ],
        do: insert_transaction(card, name, amount, "standard", category_id)

    conn = post(conn, ~p"/sign-in", email: "person@example.com", password: "correct password")
    {:ok, page, _html} = live(conn, ~p"/accounts/#{card}")

    page |> element("button", "Add reward rates") |> render_click()
    for _ <- 1..2, do: page |> element("button", "Add a rate") |> render_click()

    page
    |> form("#card-rewards-form", %{
      cents_per_point: "1",
      rates: %{
        "0" => %{rate: "6", category_id: groceries, yearly_limit: "100"},
        "1" => %{rate: "5", names: "Air France, SAS"},
        "2" => %{rate: "1"}
      }
    })
    |> render_submit()

    # 100 at 6, the 30 above the limit at 1, 100 at 5 and 100 at 1.
    assert has_element?(page, "#rewards-earned", ~r/\$12\.30\s+1,230 points/)
    assert page |> element("#card-credits tfoot") |> render() =~ "$12.30"
    refute has_element?(page, "#card-credits", "$70.00")
  end

  test "income leaves out refunds and is listed by source", %{conn: conn, checking: checking} do
    insert_transaction(checking, "Interest 0042", -7, "standard", nil)
    conn = post(conn, ~p"/sign-in", email: "person@example.com", password: "correct password")

    {:ok, page, _html} = live(conn, ~p"/income?by=month")
    assert has_element?(page, "#comparison", "$507.00")
    assert has_element?(page, "#income-sources tr", ~r/Paycheck\s+\$500\.00/)
    assert has_element?(page, "#income-sources tr", ~r/Dividends and interest\s+\$7\.00/)
    refute has_element?(page, "#income-sources", "Corner Shop")
  end

  test "growth of investments leaves out money added, but not dividends", %{conn: conn} do
    brokerage = insert_account("Brokerage", "Investment", 1000)

    Repo.query!(
      "insert into balances (account_id, date, balance) values ($1, current_date - 60, 800)",
      [brokerage]
    )

    insert_transaction(brokerage, "Direct deposit", -150, "standard", nil)
    insert_transaction(brokerage, "Dividend received", -20, "standard", nil)
    conn = post(conn, ~p"/sign-in", email: "person@example.com", password: "correct password")

    {:ok, page, _html} = live(conn, ~p"/investments?period=1m")
    assert has_element?(page, "#growth", ~r/Growth\s+\+\$50\.00/)
    assert has_element?(page, "#growth", ~r/Money added\s+\+\$150\.00/)
  end

  test "a yearly budget only counts against a month once it's used up", %{
    conn: conn,
    groceries: groceries
  } do
    conn = post(conn, ~p"/sign-in", email: "person@example.com", password: "correct password")
    {:ok, page, _html} = live(conn, ~p"/budgets")
    page |> element("button", "Copy the previous budget") |> render_click()
    assert has_element?(page, "dl", "−$50.00")

    page |> form("#add-yearly", %{category_id: groceries}) |> render_change()
    page |> form("#yearly-budget-#{groceries}", %{amount: "60"}) |> render_change()
    assert has_element?(page, "#yearly-budgets", "$10.00")
    refute has_element?(page, "dl", "−$")

    page |> form("#yearly-budget-#{groceries}", %{amount: "40"}) |> render_change()
    assert has_element?(page, "dl", "−$10.00")
  end

  test "an account without a bank gets paycheck contributions, and the rest of its change is growth",
       %{conn: conn} do
    conn = post(conn, ~p"/sign-in", email: "person@example.com", password: "correct password")
    {:ok, page, _html} = live(conn, ~p"/accounts")
    page |> element("button", "Add by hand") |> render_click()

    page
    |> form("#manual-account-form", %{
      name: "Work 401(k)",
      subtype: "401k",
      balance: "13,485.61",
      paycheck_contribution: "583.33"
    })
    |> render_submit()

    assert has_element?(page, "tr", ~r/Work 401\(k\)\s+Investments\s+\$13,485\.61/)

    # As if it was added on 11 November: paid on Friday the 13th and on the 30th.
    [%{id: id, user_id: user_id}] =
      Repo.rows!("""
      update accounts set contributions_added_until = '2026-11-11', history_valid_until = null
      where name = 'Work 401(k)' returning id, user_id
      """)

    Repo.query!("update valuations set date = '2026-11-11' where account_id = $1", [id])
    ManualAccounts.add_paycheck_contributions(user_id, ~D[2026-12-01])
    ManualAccounts.add_paycheck_contributions(user_id, ~D[2026-12-01])

    {:ok, _} =
      ManualAccounts.update(
        user_id,
        id,
        %{"name" => "Work 401(k)", "balance" => "15000", "paycheck_contribution" => "600"},
        ~D[2026-12-01]
      )

    values = Investments.daily_values(user_id, ~D[2026-11-11], ~D[2026-12-01])[id]
    assert %{added: added, growth: growth} = Investments.growth(values)
    assert Decimal.equal?(added, "1166.66")
    assert Decimal.equal?(growth, "347.73")

    plan = Retirement.get_plan(user_id)

    assert %{yearly_paycheck_contributions: 14_400.0} =
             Retirement.starting_point(plan, [], 0.0, ~D[2026-12-01])
  end

  test "the retirement page forecasts savings from the last year's income and spending", %{
    conn: conn,
    checking: checking,
    groceries: groceries
  } do
    Repo.query!("""
    insert into retirement_plans (user_id, birth_year, retirement_date)
    select id, 1990, '2055-01-01' from users
    """)

    insert_transaction(checking, "Earlier paycheck", -4000, "standard", nil)
    insert_transaction(checking, "Earlier groceries", 30_000, "standard", groceries)

    Repo.query!(
      "update transactions set date = date - interval '1 month' where name like 'Earlier%'"
    )

    conn = post(conn, ~p"/sign-in", email: "person@example.com", password: "correct password")
    {:ok, page, _html} = live(conn, ~p"/retirement")

    assert has_element?(page, "#living-costs", "$30,000")
    # A typical month's income times twelve, minus the spending.
    assert has_element?(page, "dl", ~r/Savings rate\s+38%/)
    assert has_element?(page, "#retirement-chart")

    assert render_async(page, 5000) =~
             "The same returns with the worst years right after retiring"

    forecast = page |> element("#retirement-chart") |> render()
    page |> element("button", "Add") |> render_click()

    page
    |> form("#stream-form",
      kind: "income",
      name: "Inheritance",
      annual_amount: "5000000",
      start_year: "2050",
      end_year: "2050",
      uncertain: "true"
    )
    |> render_submit()

    assert page |> element("#retirement-chart") |> render() == forecast

    render_async(page, 5000)

    earliest_year = fn row ->
      html = page |> element("#uncertain-entries tr", row) |> render()
      [_, year] = Regex.run(~r/(\d{4}), at/, html)
      year
    end

    without_inheritance = earliest_year.("Nothing")
    assert earliest_year.("Inheritance") < without_inheritance

    page |> element("button", "Settings") |> render_click()

    page
    |> form("#retirement-settings", income_after_retiring: "20,000")
    |> render_submit()

    assert has_element?(page, "#income-after-retiring", "$20,000")
    assert earliest_year.("Nothing") < without_inheritance
  end

  test "a category that the classifier chose is reviewed until a person confirms it", %{
    conn: conn,
    card: card,
    groceries: groceries
  } do
    insert_transaction(card, "Fruit stand", 12, "standard", groceries)

    Repo.query!("update transactions set category_set_by = 'bayes' where name = 'Fruit stand'")

    conn = post(conn, ~p"/sign-in", email: "person@example.com", password: "correct password")
    {:ok, page, _html} = live(conn, ~p"/")

    assert has_element?(page, "#review", "Fruit stand")
    assert has_element?(page, "#review", "Paycheck")
    refute has_element?(page, "#review", "Corner shop")

    page
    |> element("#review")
    |> render_submit(%{"transaction_id" => transaction_id("Fruit stand")})

    refute has_element?(page, "#review", "Fruit stand")
    assert has_element?(page, "#review", "Paycheck")
  end

  test "the dashboard warns about charges that look wrong until they're dismissed or excluded", %{
    conn: conn,
    card: card
  } do
    for {name, amount, days_ago} <- [
          {"Gym", 40, 133},
          {"Gym", 40, 103},
          {"Gym", 40, 72},
          {"Gym", 40, 43},
          # The bank changed how it writes this one, so it isn't missing.
          {"Streaming", 15, 134},
          {"Streaming", 15, 104},
          {"Streaming", 15, 73},
          {"Streaming", 15, 44},
          {"STR*STREAMING.COM BILL", 15, 14},
          {"Phone plan", 45, 95},
          {"Phone plan", 45, 65},
          {"Phone plan", 45, 34},
          {"Phone plan", 65, 4},
          {"Charity", 50, 2},
          {"Charity", 50, 2}
        ] do
      insert_transaction(card, name, amount, "standard", nil, days_ago)
    end

    conn = post(conn, ~p"/sign-in", email: "person@example.com", password: "correct password")
    {:ok, page, _html} = live(conn, ~p"/")

    assert has_element?(page, "#warnings li", ~r/Gym.*Usually monthly/s)
    assert has_element?(page, "#warnings li", ~r/Phone plan.*from \$45.00 to \$65.00/s)
    assert has_element?(page, "#warnings li", ~r/Charity.*appears twice/s)
    refute has_element?(page, "#warnings", "Streaming")

    page |> element("#warnings button", "Exclude one") |> render_click()
    page |> element("#warnings li:has([title='Gym']) button", "Dismiss") |> render_click()

    {:ok, page, _html} = live(conn, ~p"/")
    refute has_element?(page, "#warnings", "Charity")
    refute has_element?(page, "#warnings", "Gym")
    assert has_element?(page, "#warnings", "Phone plan")
  end

  test "edits, imports and rules change transactions and the account's balance", %{
    conn: conn,
    card: card,
    groceries: groceries
  } do
    conn = post(conn, ~p"/sign-in", email: "person@example.com", password: "correct password")
    {:ok, page, _html} = live(conn, ~p"/accounts/#{card}")

    page |> element("button", ~r/^Corner shop$/) |> render_click()

    page
    |> form("#transaction-modal form", %{amount: "-100", category_id: "", name: "Book shop"})
    |> render_submit()

    # The card starts at zero: 100 spent and 30 refunded.
    assert render(page) =~ "$70.00"

    {:ok, page, _html} = live(conn, ~p"/import")

    csv =
      "date,description,amount,category\n2026-01-05,Fruit shop,12.50,\n2026-01-06,Toy shop,20,Toys\n"

    page
    |> file_input("#upload-form", :csv, [%{name: "card.csv", content: csv, type: "text/csv"}])
    |> render_upload("card.csv")

    page |> form("#import-settings", %{account_id: card}) |> render_change()
    page |> form("#import-settings") |> render_submit()
    assert render(page) =~ "Added 2 transactions."

    {:ok, _page, html} = live(conn, ~p"/accounts/#{card}")
    assert html =~ "$102.50"

    {:ok, page, _html} = live(conn, ~p"/rules?name=shop")

    page |> form("#rule-form", %{set_category_id: groceries}) |> render_submit()
    page |> element("button", "Run now") |> render_click()

    # The person chose no category for the book shop, so the rule leaves it alone.
    assert %{"Book shop" => nil, "Fruit shop" => "Groceries", "Toy shop" => "Groceries"} =
             "select t.name, c.name as category from transactions t left join categories c on c.id = t.category_id"
             |> Repo.rows!()
             |> Map.new(&{&1.name, &1.category})
  end

  test "a rule spreads a yearly fee over its year with its category, until a person undoes it", %{
    conn: conn,
    card: card,
    groceries: groceries
  } do
    insert_transaction(card, "Yearly fee", 95, "standard", nil)
    fee = transaction_id("Yearly fee")

    conn = post(conn, ~p"/sign-in", email: "person@example.com", password: "correct password")
    {:ok, page, _html} = live(conn, ~p"/rules?name=yearly fee")

    page
    |> form("#rule-form", %{set_category_id: groceries, spread_over_year: "true"})
    |> render_submit()

    page |> element("button", "Run now") |> render_click()
    page |> element("button", "Run now") |> render_click()

    parts = Splits.list_parts(fee)
    assert Enum.map(parts, & &1.date.month) == Enum.to_list(1..12)
    assert Enum.all?(parts, &(&1.category_id == groceries))

    {:ok, _} = Splits.undo_split(fee)
    page |> element("button", "Run now") |> render_click()
    assert Splits.list_parts(fee) == []
  end

  test "moving a rule above another lets it decide the category", %{
    conn: conn,
    card: card,
    groceries: groceries
  } do
    [%{id: user_id}] = Repo.rows!("select id from users")
    {:ok, gifts} = Categories.create(user_id, %{"name" => "Gifts", "color" => "#be123c"})
    insert_transaction(card, "Toy shop", 20, "standard", nil)
    toy_shop = transaction_id("Toy shop")

    [_, toy_rule] =
      for {name, category_id} <- [{"shop", groceries}, {"toy", gifts}] do
        rule = %{
          id: nil,
          name: nil,
          position: 2,
          groups: [[%{type: "transaction_name", operator: "like", value: name}]],
          actions: %{set_category_id: category_id}
        }

        {:ok, id} = Rules.save(user_id, rule)
        id
      end

    Rules.run(user_id)
    assert TransactionEditing.get(user_id, toy_shop).category_id == groceries

    conn = post(conn, ~p"/sign-in", email: "person@example.com", password: "correct password")
    {:ok, page, _html} = live(conn, ~p"/rules")
    page |> element("#rules") |> render_hook("move", %{id: toy_rule, position: 1})
    page |> element("button", "Run now") |> render_click()
    assert TransactionEditing.get(user_id, toy_shop).category_id == gifts
  end

  test "saving a category renames, adds, moves and removes its subcategories together", %{
    conn: conn,
    card: card,
    groceries: groceries
  } do
    [%{id: user_id}] = Repo.rows!("select id from users")
    {:ok, bakery} = Categories.create(user_id, %{"name" => "Bakery", "parent_id" => groceries})
    {:ok, _} = Categories.create(user_id, %{"name" => "Market", "parent_id" => groceries})
    {:ok, _} = Categories.create(user_id, %{"name" => "Toys", "parent_id" => groceries})
    {:ok, home} = Categories.create(user_id, %{"name" => "Home", "color" => "#112233"})
    insert_transaction(card, "Bread", 5, "standard", bakery)

    conn = post(conn, ~p"/sign-in", email: "person@example.com", password: "correct password")
    {:ok, page, _html} = live(conn, ~p"/budgets")
    page |> element("button", "Copy the previous budget") |> render_click()
    page |> element("button[aria-label='Edit Groceries']") |> render_click()
    page |> element("button[aria-label='Remove Bakery']") |> render_click()
    page |> element("button", "Add subcategory") |> render_click()

    names = %{"0" => "Farmers market", "1" => "Toys", "2" => "Bakery"}

    page
    |> form("#category-form", %{
      name: "Food",
      subcategory_names: names,
      subcategory_move_to: %{"1" => home}
    })
    |> render_submit()

    refute has_element?(page, "#category-modal")

    assert [
             {"Food", 3},
             {"Food / Bakery", 0},
             {"Food / Farmers market", 0},
             {"Home", 0},
             {"Home / Toys", 0}
           ] = for(c <- Categories.list(user_id), do: {c.full_name, c.transaction_count})
  end

  test "an invited person makes an account and neither person can reach the other's data", %{
    conn: conn,
    checking: checking,
    groceries: groceries
  } do
    owner = post(conn, ~p"/sign-in", email: "person@example.com", password: "correct password")
    {:ok, page, _html} = live(owner, ~p"/invite")
    page |> element("button", "Create link") |> render_click()
    [_, sign_up_path] = Regex.run(~r{http://[^/]+(/sign-up/[^"]+)}, render(page))

    assert conn |> get(sign_up_path) |> html_response(200) =~ "Create your account"
    new_person = [email: "other@example.com", password: "another long password"]
    other = post(conn, sign_up_path, new_person)
    assert redirected_to(other) == "/"
    assert conn |> post(sign_up_path, new_person) |> html_response(422) =~ "already used"

    for path <-
          ~w(/ /?period=all /transactions /budgets /retirement /accounts /rules /import) do
      {:ok, _page, html} = live(other, path)
      refute html =~ "Paycheck"
      refute html =~ "Checking"
      refute html =~ "Corner shop"
    end

    assert {:error, {:live_redirect, %{to: "/"}}} = live(other, ~p"/accounts/#{checking}")

    [%{id: other_id}] =
      Repo.rows!("select id from users where email = 'other@example.com'")

    paycheck = transaction_id("Paycheck")
    assert TransactionEditing.get(other_id, paycheck) == nil
    assert TransactionEditing.set_category(other_id, [paycheck], nil) == 0
    assert {:error, _} = Categories.delete(other_id, groceries, nil)

    # The same amount on the same day would otherwise be linked as a transfer.
    [others_account] =
      Repo.rows!(
        """
        insert into accounts (user_id, name, type) values ($1::uuid, 'Theirs', 'Depository')
        returning id
        """,
        [other_id]
      )

    insert_transaction(others_account.id, "Rent", 500, "standard", nil)
    rent = transaction_id("Rent")
    {:ok, _} = Transfers.link_matching()
    assert Transfers.other_side(rent) == nil
    assert Transfers.possible_other_sides(rent) == []
    assert TransactionEditing.set_category(other_id, [rent], groceries) == 0

    Rules.run(other_id)

    assert [%{count: 0}] =
             Repo.rows!(
               "select count(*) from transactions where account_id = $1 and rules_checked_at is not null",
               [checking]
             )
  end

  test "people can sign up without an invite unless signups are turned off", %{conn: conn} do
    allow_signups = &Application.put_env(:sense, :signups_allowed, &1)
    allowed_before = Application.fetch_env!(:sense, :signups_allowed)
    on_exit(fn -> allow_signups.(allowed_before) end)

    sign_up = fn email, timezone ->
      post(conn, ~p"/sign-up", email: email, password: "a long password", timezone: timezone)
    end

    allow_signups.(true)
    assert conn |> get(~p"/sign-in") |> html_response(200) =~ "Create an account"
    new_person = sign_up.("new@example.com", "America/Denver")
    assert {:ok, _page, _html} = live(new_person, ~p"/")
    assert redirected_to(sign_up.("unknown-timezone@example.com", "Nowhere")) == "/"

    allow_signups.(false)
    refute conn |> get(~p"/sign-in") |> html_response(200) =~ "Create an account"
    assert conn |> get(~p"/sign-up") |> redirected_to() == "/sign-in"

    assert "late@example.com" |> sign_up.("America/Denver") |> html_response(422) =~
             "need an invite"

    assert [
             %{email: "new@example.com", timezone: "America/Denver"},
             %{email: "unknown-timezone@example.com", timezone: "America/New_York"}
           ] =
             Repo.rows!(
               "select email, timezone from users where email <> 'person@example.com' order by email"
             )
  end

  test "each person saves their own Plaid keys, which are encrypted and never shown again", %{
    conn: conn
  } do
    Req.Test.stub(Sense.Plaid, fn conn ->
      case Plug.Conn.get_req_header(conn, "plaid-secret") do
        ["right-secret"] ->
          Req.Test.json(conn, %{"link_token" => "link"})

        _ ->
          conn
          |> Plug.Conn.put_status(400)
          |> Req.Test.json(%{"error_code" => "INVALID_API_KEYS"})
      end
    end)

    conn = post(conn, ~p"/sign-in", email: "person@example.com", password: "correct password")
    {:ok, page, _html} = live(conn, ~p"/accounts")
    Req.Test.allow(Sense.Plaid, self(), page.pid)

    save = fn secret ->
      page |> element("button", "Add your Plaid keys") |> render_click()
      page |> form("#plaid-keys-form", client_id: "my-client", secret: secret) |> render_submit()
    end

    assert save.("wrong-secret") =~ "Plaid doesn&#39;t recognize"
    assert Repo.rows!("select * from plaid_keys") == []

    save.("right-secret")
    refute has_element?(page, "#plaid-keys-form")
    [saved] = Repo.rows!("select encrypted_client_id, encrypted_secret from plaid_keys")
    refute inspect(saved) =~ "my-client"
    refute inspect(saved) =~ "right-secret"

    {:ok, page, _html} = live(conn, ~p"/accounts")
    html = page |> element("button", "Plaid keys") |> render_click()
    assert html =~ "Replace your Plaid keys"
    refute html =~ "my-client"
    refute html =~ "right-secret"
  end

  defp transaction_id(name) do
    [%{id: id}] = Repo.rows!("select id from transactions where name = $1", [name])
    id
  end

  defp insert_account(name, type, balance) do
    [account] =
      Repo.rows!(
        """
        insert into accounts (user_id, name, type, balance)
        select id, $1, $2, $3 from users where email = 'person@example.com'
        returning id
        """,
        [name, type, balance]
      )

    Repo.query!(
      """
      insert into balances (account_id, date, balance)
      values ($1::uuid, current_date - 1, $2)
      """,
      [account.id, balance]
    )

    account.id
  end

  defp insert_transaction(account_id, name, amount, kind, category_id, days_ago \\ 0) do
    Repo.query!(
      """
      insert into transactions (account_id, user_id, name, amount, kind, category_id, date)
      select id, user_id, $2, $3, $4, $5, (now() at time zone 'America/New_York')::date - $6::int
      from accounts where id = $1
      """,
      [account_id, name, amount, kind, category_id, days_ago]
    )
  end
end
