defmodule Sense.SyncTest do
  use SenseWeb.ConnCase, async: true

  import ExUnit.CaptureLog

  alias Sense.{AccountHistory, Accounts, Banks, Repo, Sync, Today, TokenEncryption}

  setup do
    [user] =
      Repo.rows!("""
      insert into users (email, password_digest, timezone)
      values ('person@example.com', '', 'America/New_York')
      returning id
      """)

    Repo.query!(
      """
      insert into plaid_items (user_id, name, plaid_id, access_token)
      values ($1::uuid, 'Bank', 'bank', $2)
      """,
      [user.id, TokenEncryption.encrypt("secret token")]
    )

    Req.Test.stub(Sense.Plaid, &Req.Test.json(&1, %{"link_token" => "link"}))
    :ok = Banks.save_plaid_keys(user.id, "client", "secret")

    Req.Test.stub(Sense.MarketPrices, &Plug.Conn.send_resp(&1, 404, ""))
    %{today: Today.date(user.id), user_id: user.id}
  end

  test "a sync adds accounts, keeps edits, replaces pending transactions and links transfers", %{
    today: today,
    user_id: user_id
  } do
    accounts = [
      account("checking", "depository", "checking", 1000),
      account("savings", "depository", "savings", 50),
      account("card", "credit", "credit card", 90),
      account("broker", "investment", "brokerage", 550)
    ]

    pending = transaction("pending", "card", 20, today, %{"pending" => true})

    stub_plaid(accounts, "position 1", %{
      "added" => [
        pending,
        transaction("shop", "card", 70, today),
        transaction("mistake", "savings", 5, Date.add(today, -3)),
        transaction("old", "savings", 11, Date.add(today, -10)),
        transaction("payment out", "checking", 300, today),
        transaction("payment in", "card", -300, Date.add(today, -1)),
        transaction("moved out", "checking", 400, today, %{"pending" => true}),
        transaction("moved in", "savings", -400, today)
      ]
    })

    assert Sync.run() == []

    assert %{"checking" => "1000", "card" => "90", "broker" => "550"} = balances()
    assert [%{quantity: quantity}] = Repo.rows!("select distinct quantity from positions")
    assert Decimal.equal?(quantity, 5)

    assert %{"payment out" => %{kind: "cc_payment"}, "payment in" => %{kind: "funds_movement"}} =
             transactions()

    assert transactions()["moved in"].kind == "funds_movement"
    pending_id = transactions()["pending"].id

    Repo.query!("""
    update transactions set name = 'My name', edited_fields = '{name}'
    where external_id = 'shop'
    """)

    stub_plaid(accounts, "position 2", %{
      "added" => [
        transaction("posted", "card", 24, today, %{"pending_transaction_id" => "pending"}),
        transaction("moved less", "checking", 390, today, %{
          "pending_transaction_id" => "moved out"
        }),
        transaction("late", "checking", 8, Date.add(today, -5))
      ],
      "modified" => [transaction("shop", "card", 70, today)],
      "removed" => [%{"transaction_id" => "mistake", "account_id" => "savings"}]
    })

    assert Sync.run() == []

    saved_history = history()
    Repo.query!("update accounts set history_valid_until = null")
    AccountHistory.bring_all_up_to_date(user_id, today)
    assert history() == saved_history

    saved = transactions()
    assert saved["shop"].name == "My name"
    assert Decimal.equal?(saved["posted"].amount, 24)
    assert saved["posted"].id == pending_id
    # The amounts of the two sides aren't the same anymore.
    assert %{"moved less" => %{kind: "standard"}, "moved in" => %{kind: "standard"}} = saved
    refute Map.has_key?(saved, "pending")
    refute Map.has_key?(saved, "mistake")
    assert_received {:cursor, nil}
    assert_received {:cursor, "position 1"}
  end

  test "an investment account is worth its holdings and reported cash, not an older balance", %{
    today: today
  } do
    accounts = [account("broker", "investment", "brokerage", 9000)]

    securities = [
      %{"security_id" => "cash", "ticker_symbol" => "CUR:USD", "type" => "cash"},
      %{
        "security_id" => "bond",
        "ticker_symbol" => nil,
        "name" => "Town bond",
        "type" => "other"
      },
      %{
        "security_id" => "cd 1",
        "ticker_symbol" => "BANK.CD.5.10",
        "name" => "BANK CD 5.10000 10/16/2029"
      },
      %{
        "security_id" => "cd 2",
        "ticker_symbol" => "BANK.CD.5.10",
        "name" => "BANK CD 5.10000 10/01/2031"
      }
    ]

    holdings =
      for {id, value} <- [{"cash", 40}, {"bond", 200}, {"cd 1", 10}, {"cd 2", 20}] do
        %{
          "account_id" => "broker",
          "security_id" => id,
          "quantity" => value,
          "institution_price" => 1,
          "institution_value" => value,
          "institution_price_as_of" => Date.to_iso8601(today)
        }
      end

    stub_plaid(accounts, "position 1", %{}, holdings, securities)
    assert Sync.run() == []

    assert %{"broker" => "770"} = balances()

    assert [balance] =
             Repo.rows!("select cash_balance from balances where date = $1", [today])

    assert Decimal.equal?(balance.cash_balance, 40)

    # The bank gives both certificates of deposit the same ticker.
    [account] = Repo.rows!("select id from accounts")

    assert [
             %{ticker: "BANK CD 5.10000 10/16/2029", maturity_date: ~D[2029-10-16]},
             %{maturity_date: ~D[2031-10-01]}
           ] = Accounts.list_maturing_holdings([account.id])
  end

  test "a certificate of deposit that matures doesn't change what the account was worth", %{
    today: today
  } do
    [account] =
      Repo.rows!("""
      insert into accounts (user_id, name, type, balance, plaid_item_id, plaid_id)
      select user_id, 'Brokerage', 'Investment', 1100, id, 'broker' from plaid_items
      returning id
      """)

    for {name, amount, days_ago} <- [
          {"BANK CD 3.6 - REDEMPTION PAYOUT BANK CD 3.6 (Cash)", -1000, 2},
          {"Direct deposit", -100, 4}
        ] do
      Repo.query!(
        """
        insert into transactions (account_id, user_id, name, amount, date, kind)
        select id, user_id, $2, $3, $4, 'funds_movement' from accounts where id = $1
        """,
        [account.id, name, amount, Date.add(today, -days_ago)]
      )
    end

    AccountHistory.bring_up_to_date(account.id, today)

    balances =
      Repo.rows!("select balance from balances where account_id = $1 order by date", [account.id])

    assert Enum.map(balances, &Decimal.to_integer(&1.balance)) == [
             1000,
             1100,
             1100,
             1100,
             1100,
             1100
           ]
  end

  test "when saving fails, nothing is saved and the next sync asks for the same changes", %{
    today: today
  } do
    accounts = [account("checking", "depository", "checking", 1000)]

    stub_plaid(accounts, "position 1", %{
      "added" => [
        transaction("good", "checking", 1, today),
        transaction("bad", "checking", 1, today, %{"date" => "not a date"})
      ]
    })

    log = capture_log(fn -> assert [{"Bank", _reason}] = Sync.run() end)
    assert log =~ "Could not sync Bank"
    assert transactions() == %{}
    assert [%{next_cursor: nil}] = Repo.rows!("select next_cursor from plaid_items")
  end

  defp stub_plaid(accounts, next_cursor, changes, more_holdings \\ [], more_securities \\ []) do
    test = self()

    Req.Test.stub(Sense.Plaid, fn conn ->
      response =
        case conn.request_path do
          "/accounts/get" ->
            products = ["transactions", "investments"]
            %{"accounts" => accounts, "item" => %{"billed_products" => products}}

          "/item/get" ->
            %{
              "status" => %{
                "investments" => %{"last_successful_update" => "2026-01-01T00:00:00Z"}
              }
            }

          "/transactions/sync" ->
            assert conn.body_params["access_token"] == "secret token"
            assert Plug.Conn.get_req_header(conn, "plaid-client-id") == ["client"]
            assert Plug.Conn.get_req_header(conn, "plaid-secret") == ["secret"]
            send(test, {:cursor, conn.body_params["cursor"]})

            Map.merge(
              %{"added" => [], "modified" => [], "removed" => []},
              Map.merge(changes, %{"has_more" => false, "next_cursor" => next_cursor})
            )

          "/investments/holdings/get" ->
            %{
              "holdings" => [
                %{
                  "account_id" => "broker",
                  "security_id" => "fund",
                  "quantity" => 5,
                  "institution_price" => 100,
                  "institution_value" => 500.0,
                  "institution_price_as_of" => nil,
                  "cost_basis" => 400
                }
                | more_holdings
              ],
              "securities" => [
                %{"security_id" => "fund", "ticker_symbol" => "FUND"} | more_securities
              ]
            }

          "/investments/transactions/get" ->
            %{
              "investment_transactions" => [],
              "securities" => [],
              "total_investment_transactions" => 0
            }
        end

      Req.Test.json(conn, response)
    end)
  end

  defp account(id, type, subtype, balance) do
    %{
      "account_id" => id,
      "name" => id,
      "mask" => "1234",
      "type" => type,
      "subtype" => subtype,
      "balances" => %{"current" => balance, "available" => nil, "iso_currency_code" => "USD"}
    }
  end

  defp transaction(id, account_id, amount, date, fields \\ %{}) do
    Map.merge(
      %{
        "transaction_id" => id,
        "account_id" => account_id,
        "amount" => amount,
        "date" => Date.to_iso8601(date),
        "name" => id,
        "original_description" => id,
        "pending" => false
      },
      fields
    )
  end

  defp history do
    Repo.rows!("select account_id, date, balance, cash_balance from balances order by 1, 2") ++
      Repo.rows!(
        "select account_id, security_id, held_during, quantity, average_cost from positions order by 1, 2, 3"
      )
  end

  defp balances do
    Map.new(Repo.rows!("select name, balance from accounts"), fn account ->
      {account.name, account.balance |> Decimal.normalize() |> Decimal.to_string(:normal)}
    end)
  end

  defp transactions do
    """
    select id, external_id, name, amount, kind from transactions
    """
    |> Repo.rows!()
    |> Map.new(&{&1.external_id, &1})
  end
end
