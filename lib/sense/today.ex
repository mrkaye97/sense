defmodule Sense.Today do
  @doc "Today's date in the user's time zone."
  def date do
    [%{today: today}] =
      Sense.Repo.rows!("select (now() at time zone timezone)::date as today from users")

    today
  end
end
