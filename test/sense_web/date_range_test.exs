defmodule SenseWeb.DateRangeTest do
  use ExUnit.Case, async: true

  alias SenseWeb.DateRange

  test "compares a range in progress with as many days of the one before, and a finished one with all of it" do
    for {params, today, expected} <- [
          {%{"by" => "month", "from" => "2026-03-01"}, ~D[2026-03-30],
           {~D[2026-03-01], ~D[2026-03-30], ~D[2026-02-01], ~D[2026-02-28]}},
          {%{"by" => "month", "from" => "2026-02-01"}, ~D[2026-03-30],
           {~D[2026-02-01], ~D[2026-02-28], ~D[2026-01-01], ~D[2026-01-31]}},
          {%{"by" => "quarter", "from" => "2026-01-01"}, ~D[2026-02-10],
           {~D[2026-01-01], ~D[2026-02-10], ~D[2025-10-01], ~D[2025-11-10]}},
          {%{"by" => "year", "from" => "2025-01-01"}, ~D[2026-03-30],
           {~D[2025-01-01], ~D[2025-12-31], ~D[2024-01-01], ~D[2024-12-31]}},
          {%{"by" => "custom", "from" => "2026-03-11", "to" => "2027-01-01"}, ~D[2026-03-20],
           {~D[2026-03-11], ~D[2026-03-20], ~D[2026-03-01], ~D[2026-03-10]}}
        ] do
      range = DateRange.from_params(params, ~D[2020-01-01], today)
      assert {range.from, range.until, range.previous_from, range.previous_until} == expected
    end
  end
end
