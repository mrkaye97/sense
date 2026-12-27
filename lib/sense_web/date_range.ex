defmodule SenseWeb.DateRange do
  @moduledoc """
  The dates a report covers: a month, a quarter, a year, or two chosen dates, with
  the dates before them to compare with. While it's in progress, `until` is today and
  `previous_until` is as many days into the previous range.
  """

  @enforce_keys [
    :kind,
    :from,
    :to,
    :until,
    :previous_from,
    :previous_to,
    :previous_until,
    :in_progress
  ]
  defstruct @enforce_keys

  @kinds [{"month", "Month"}, {"quarter", "Quarter"}, {"year", "Year"}, {"custom", "Custom"}]

  def kinds, do: @kinds

  @doc "This month when the params have no valid dates between `first_date` and today."
  def from_params(%{"by" => "custom"} = params, first_date, today) do
    with {:ok, from} <- Date.from_iso8601(params["from"] || ""),
         {:ok, to} <- Date.from_iso8601(params["to"] || ""),
         from = Enum.max([from, first_date], Date),
         to = Enum.min([to, today], Date),
         false <- Date.after?(from, to) do
      days = Date.diff(to, from) + 1
      build("custom", from, to, Date.add(from, -days), today)
    else
      _ -> containing("month", today, today)
    end
  end

  def from_params(params, _first_date, today) do
    kind = if params["by"] in ~w(quarter year), do: params["by"], else: "month"

    with {:ok, date} <- Date.from_iso8601(params["from"] || ""),
         false <- Date.after?(date, today) do
      containing(kind, date, today)
    else
      _ -> containing(kind, today, today)
    end
  end

  def to_params(range), do: params_for_kind(range, range.kind)

  @doc "The params for a range of this kind that covers the end of this one."
  def params_for_kind(range, "custom") do
    %{by: "custom", from: Date.to_iso8601(range.from), to: Date.to_iso8601(range.until)}
  end

  def params_for_kind(range, kind),
    do: %{by: kind, from: kind |> first_day(range.until) |> Date.to_iso8601()}

  defp containing(kind, date, today) do
    from = first_day(kind, date)
    build(kind, from, last_day(kind, from), shift(kind, from, -1), today)
  end

  defp build(kind, from, to, previous_from, today) do
    until = Enum.min([to, today], Date)
    in_progress = kind != "custom" and not Date.after?(today, to)
    previous_to = Date.add(from, -1)
    same_day = Date.add(previous_from, Date.diff(until, from))

    %__MODULE__{
      kind: kind,
      from: from,
      to: to,
      until: until,
      previous_from: previous_from,
      previous_to: previous_to,
      previous_until:
        if(in_progress, do: Enum.min([same_day, previous_to], Date), else: previous_to),
      in_progress: in_progress
    }
  end

  @doc "The same range, compared with the same dates a year earlier."
  def compared_with_last_year(range) do
    previous_from = Date.shift(range.from, year: -1)

    previous_to =
      if range.kind == "custom",
        do: Date.shift(range.to, year: -1),
        else: last_day(range.kind, previous_from)

    previous_until =
      if range.in_progress, do: Date.shift(range.until, year: -1), else: previous_to

    %{
      range
      | previous_from: previous_from,
        previous_to: previous_to,
        previous_until: previous_until
    }
  end

  def label(%{kind: "custom", from: from, until: until}) when from == until,
    do: Calendar.strftime(from, "%b %-d, %Y")

  def label(%{kind: "custom", from: from, until: until}) do
    from_format = if from.year == until.year, do: "%b %-d", else: "%b %-d, %Y"
    "#{Calendar.strftime(from, from_format)} – #{Calendar.strftime(until, "%b %-d, %Y")}"
  end

  def label(range), do: label(range.kind, range.from)

  def previous_label(%{kind: "custom"} = range) do
    days = Date.diff(range.from, range.previous_from)

    cond do
      Date.add(range.previous_to, 1) != range.from ->
        label(%{kind: "custom", from: range.previous_from, until: range.previous_to})

      days == 1 ->
        "the day before"

      true ->
        "the #{days} days before"
    end
  end

  def previous_label(%{kind: "month", from: %{year: year}, previous_from: %{year: year}} = range),
    do: Calendar.strftime(range.previous_from, "%B")

  def previous_label(range), do: label(range.kind, range.previous_from)

  @doc "What the earlier dates are, short enough for a table's heading."
  def previous_heading(range) do
    cond do
      Date.add(range.previous_to, 1) != range.from -> "Previous year"
      range.kind == "custom" -> "Previous period"
      true -> "Previous #{range.kind}"
    end
  end

  def previous_until_label(%{until: until, previous_until: previous_until}) do
    format = if previous_until.year == until.year, do: "%b %-d", else: "%b %-d, %Y"
    Calendar.strftime(previous_until, format)
  end

  @doc "Every range of this kind, newest first, as `{group, [{first_day, label}]}`."
  def options(kind, first_date, last_date) do
    first_day(kind, last_date)
    |> Stream.iterate(&shift(kind, &1, -1))
    |> Enum.take_while(&(not Date.before?(&1, first_day(kind, first_date))))
    |> Enum.chunk_by(& &1.year)
    |> Enum.map(fn dates ->
      {to_string(hd(dates).year), Enum.map(dates, &{Date.to_iso8601(&1), label(kind, &1)})}
    end)
  end

  defp label("month", date), do: Calendar.strftime(date, "%B %Y")
  defp label("quarter", date), do: "Q#{Date.quarter_of_year(date)} #{date.year}"
  defp label("year", date), do: to_string(date.year)

  defp first_day("month", date), do: Date.beginning_of_month(date)
  defp first_day("quarter", date), do: %{date | month: Date.quarter_of_year(date) * 3 - 2, day: 1}
  defp first_day("year", date), do: %{date | month: 1, day: 1}

  defp last_day(kind, first_day), do: first_day |> then(&shift(kind, &1, 1)) |> Date.add(-1)

  defp shift("month", date, count), do: Date.shift(date, month: count)
  defp shift("quarter", date, count), do: Date.shift(date, month: count * 3)
  defp shift("year", date, count), do: Date.shift(date, year: count)
end
