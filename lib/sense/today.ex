defmodule Sense.Today do
  @doc "Today's date in the user's time zone."
  def date(user_id) do
    [%{today: today}] =
      Sense.Repo.rows!(
        "select (now() at time zone timezone)::date as today from users where id = $1::text::uuid",
        [user_id]
      )

    today
  end
end
