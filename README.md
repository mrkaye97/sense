# Sense

Sense is the personal finance app I use to keep track of my own money. It started as a fork of [Sure](https://github.com/we-promise/sure), which is great, but does a lot more than I need. So I cut it down to the parts I actually use, and then rewrote those in Elixir and Phoenix LiveView, mostly to make it faster and less memory-heavy (since I run it on my RaspberryPi). The name is a play on "cents" (currency) and "sense" (like the thing you have if you're investing some of your money).

It's opinionated. It only supports:

- **Plaid** for connecting to banks, plus CSV imports for everything else
- **US dollars**
- **English**

If you need anything beyond that, I'd recommend using [Sure](https://github.com/we-promise/sure) itself.

## What it does

- **Dashboard.** Spending, income, net cash, and net worth in one place, along with any transactions that still need a category.
- **Warnings about charges that look wrong.** The dashboard points out charges that show up twice, monthly payments that never came (rent included), and subscriptions that quietly got more expensive. It never changes anything by itself.
- **Automatic categories.** Your rules run first, in the order you put them in. Anything they miss gets a guess from a small naive Bayes classifier trained on your own transactions, which leaves the category blank if it isn't confident. Neither one will ever overwrite something you've edited by hand.
- **Transfers.** Paying off a credit card isn't spending, so Sense looks for the two sides of a transfer (opposite amounts in two of your accounts, within four days of each other) and links them, so neither one is counted.
- **Budgets.** These are monthly by default, and a category can carry over whatever's left to the next month (overspending isn't carried). For uneven spending like travel, you can set a budget for the whole year instead.
- **Spending and income reports.** Spending by category and income by source, compared with earlier months and years. You can also split a transaction, or spread a yearly charge over twelve months.
- **Investments.** Holdings across all of your accounts, and how much they've grown _without counting the money you put in_.
- **A weekly email, if you want one.** What you spent, charges worth checking, transactions to review, banks that stopped syncing, and CDs or bonds that are about to mature. Everyone turns it on for themselves in Settings.
- **Accounts Plaid can't reach.** You enter the balance every now and then, and Sense can add your 401(k) contributions every payday in between.
- **Retirement planning.** A year-by-year forecast plus 5,000 simulated market histories, compared with how much you've really been saving, as opposed to how much you think you have.
- **Multiple people.** Everyone gets their own account, and nobody can see anyone else's finances.

## What I removed from Sure

This is the stuff I wasn't using:

- Every bank, brokerage, and crypto integration other than Plaid
- The AI assistant and insights
- Other currencies and languages
- Sharing finances between people, and single sign-on
- Goals and recurring bills
- Property and loan accounts

## How syncing works

Every six hours, or whenever you press "Sync now" on the Accounts page, Sense asks your banks for new transactions and holdings, gets prices from Yahoo Finance, and then updates balances, transfers, and categories. Banks often take a moment to come back with anything new, so it all runs a second time five minutes later.

Importantly, a sync only does work for things that changed. Each account keeps track of the last day its balance history is correct for, in `accounts.history_valid_until`. When a transaction, holding, or price changes, a database trigger moves that date back, and only the days after it are calculated again. Similarly, rules only run on new and changed transactions, unless you've changed a rule, in which case they run on everything.

To connect a bank, you'll need your own Plaid keys, which you add on the Accounts page. Everyone on a server uses their own. They're encrypted in the database with `SECRET_KEY_BASE`, and once you've saved them, the app never shows them again. You can replace them, but only with keys from the same Plaid account, because that's the only one your connected banks will work with.

> _Note: The six-hour schedule only runs in production. A local copy of your production database can't sync your banks at all, since it can't decrypt your keys without the same `SECRET_KEY_BASE`._

## Running it locally

You'll need Elixir and Postgres 18. In development, Sense expects a database called `sense_dev` on port 5433. Mine runs in a container called `sense-postgres`, with a copy of my production data:

```sh
docker start sense-postgres
mix setup
mix ecto.migrate
mix phx.server
```

Then open http://localhost:4000, and either sign in or create an account.

`mix test` creates its own database, so it won't touch your data.

There's also no ORM-style querying here. All of the database access is raw SQL, because I like SQL, and because most of what this app does is add things up, which Postgres is very good at.

## Running it in production

I run Sense on a Raspberry Pi. `docker build -t sense .` builds an image that listens on port 3000, migrates the database when it starts, and responds on `/up` once it's healthy. It needs these environment variables:

- `DB_HOST`, `POSTGRES_USER`, `POSTGRES_PASSWORD`, and `POSTGRES_DB`, plus `DB_PORT` if it isn't 5432
- `APP_DOMAIN`, which is the domain you're serving it from, over HTTPS
- `SECRET_KEY_BASE`, which also encrypts everyone's Plaid keys and access tokens. **If you change it, everyone will need to add their keys and connect their banks again.**

To send the weekly emails and links to reset a forgotten password, it also needs an SMTP server. Without these, everything else still works:

- `SMTP_HOST`, `SMTP_USERNAME`, and `SMTP_PASSWORD`. For Gmail, that's `smtp.gmail.com`, your address, and an app password
- `SMTP_PORT`, if it isn't 587
- `SMTP_FROM`, if emails should come from a different address than `SMTP_USERNAME`

## Letting people sign up

By default, anyone who can reach your server can create an account. If your server is open to the internet, you'll probably want to set `SIGNUPS_ALLOWED=false` once you've created your own.

You can still invite people with signups turned off. "Invite" in the menu creates a link that's good for one new account, and expires after seven days.

There's one sync for the whole server, so whoever presses "Sync now" syncs everyone's banks.

## Using the Sure iOS app

Sense implements enough of Sure's API for its iOS app to work. Enter the address of your Sense server in the app, and sign in with your usual email and password.

Accounts, transactions, splits, and budgets all work, but a number of things don't:

- Bills, transfers, rules, tags, and chat
- Imports, exports, and sync history
- Adding categories, changing trades, and updating an account's value
- Deleting a transaction that came from a bank
- Single sign-on, and resetting or deleting your account

The app stays signed in using tokens that aren't stored anywhere, which means there's no list of devices to sign out of. Changing your password in Settings signs you out of the app and of other browsers.

## License and credits

Sense is licensed under the [AGPLv3](LICENSE), like Sure, which is itself a fork of [Maybe Finance](https://github.com/maybe-finance/maybe). A big thank you to the people who built both of them.

This app is not affiliated with or endorsed by Maybe Finance Inc. or the Sure project. "Maybe" is a trademark of Maybe Finance Inc.
