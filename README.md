# Sense

A barebones personal finance app. It started as a fork of
[Sure](https://github.com/we-promise/sure), cut down to what I use and rewritten in Elixir
and Phoenix LiveView for performance.

It only supports:

- **Plaid** for bank connections, plus CSV import
- **English**
- **US dollars**

If you need anything else, use [Sure](https://github.com/we-promise/sure) itself.

## What it does

- Net worth, spending and income on one dashboard
- Balance history for every account, and holdings for investment accounts
- Accounts your bank connection can't reach, with 401(k) contributions added every payday
- Transactions you can search, sort, split and categorize
- Rules that rename and categorize transactions
- Budgets for each month, or for the whole year for uneven spending such as travel
- Spending by category and income by source, compared with earlier months and years
- Investments across all accounts: holdings, and growth without the money you added
- Retirement planning, compared with how much you really saved
- Separate accounts for several people, who can't see each other's finances
- An API for the Sure iOS app

## What I removed from Sure

I took out the features I wasn't using, including:

- Every bank, brokerage and crypto integration except Plaid
- The AI assistant and insights
- Other currencies and languages
- Sharing finances between people, and single sign-on
- Goals and recurring bills
- Property and loan accounts

## Development

All database access is raw SQL. Postgres 18 runs in the `sense-postgres` container on
port 5433, with a copy of the production database in `sense_dev`.

```sh
docker start sense-postgres
mix setup
mix ecto.migrate
mix phx.server
```

Then open http://localhost:4000 and sign in with your usual email and password.

`mix test` creates its own database.

## Syncing with banks

Every six hours, and when you press "Sync now" on the Accounts page, `Sense.Sync` asks
the banks for new transactions, gets holdings and prices, and updates balances,
transfers and rules. It runs again five minutes later, because banks take a
moment to answer.

A sync only works on what changed. When an entry, bank holding or price changes, database
triggers lower `accounts.history_valid_until`, and only the days after it are calculated
again. Rules run on new and changed transactions, or on all of them after a rule changed.

Syncing is off unless `SYNC_ENABLED=true` is set. Turn it on in one place only. It
needs `PLAID_CLIENT_ID` and `PLAID_SECRET`.

## More people

"Invite" in the menu makes a link that creates one account. It works for seven days.
A sync covers everyone's banks, whoever starts it.

## The Sure iOS app

Enter the address of your Sense server in the app, then sign in with your usual email and
password. Bills, transfers, rules, sync history, account value updates, chat, tags, imports, exports
and single sign-on don't work in the app. Neither do adding categories, changing trades, or
resetting or deleting your account. A transaction from a bank can't be deleted.

The app stays signed in with tokens that aren't stored anywhere. Changing someone's
`password_digest` signs them out of the app on every device.

## Production

`docker build -t sense .` makes an image that listens on port 3000, updates the
database when it starts, and answers on `/up` when it's healthy. It needs:

- `DB_HOST`, `DB_PORT`, `POSTGRES_USER`, `POSTGRES_PASSWORD`, `POSTGRES_DB`
- `APP_DOMAIN`
- `SECRET_KEY_BASE`. It also encrypts the saved Plaid access tokens, so if it changes,
  every bank has to be added again.

## License and credits

[AGPLv3](LICENSE), like Sure, which is itself a fork of
[Maybe Finance](https://github.com/maybe-finance/maybe). This app is not affiliated with
or endorsed by Maybe Finance Inc. or the Sure project. "Maybe" is a trademark of Maybe
Finance Inc.
