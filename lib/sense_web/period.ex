defmodule SenseWeb.Period do
  @labels [{"1m", "1M"}, {"3m", "3M"}, {"ytd", "YTD"}, {"1y", "1Y"}, {"5y", "5Y"}, {"all", "All"}]
  @keys Enum.map(@labels, &elem(&1, 0))

  def labels, do: @labels

  def key(%{"period" => key}) when key in @keys, do: key
  def key(_params), do: "3m"

  def first_date("1m", _user_id, today), do: Date.shift(today, month: -1)
  def first_date("3m", _user_id, today), do: Date.shift(today, month: -3)
  def first_date("ytd", _user_id, today), do: %{today | month: 1, day: 1}
  def first_date("1y", _user_id, today), do: Date.shift(today, year: -1)
  def first_date("5y", _user_id, today), do: Date.shift(today, year: -5)
  def first_date("all", user_id, today), do: Sense.BalanceHistory.first_date(user_id) || today
end
