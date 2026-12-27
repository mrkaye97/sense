defmodule Sense.RetirementSimulationTest do
  use ExUnit.Case, async: true

  alias Sense.RetirementSimulation

  @plan %{
    as_of: ~D[2026-07-02],
    assets: 100.0,
    yearly_savings: 100.0,
    annual_return: 0.0,
    inflation: 0.0,
    volatility: 0.0,
    birth_year: 1970,
    end_age: 60,
    streams: [
      %{
        kind: "expense",
        amount: 120.0,
        start_year: nil,
        end_year: nil,
        indexed: true,
        only_in_retirement: true
      },
      %{
        kind: "income",
        amount: 20.0,
        start_year: 2029,
        end_year: nil,
        indexed: false,
        only_in_retirement: false
      }
    ]
  }

  test "saves until retirement, then pays living costs from what was saved" do
    # Half of 2026 is left. Living costs only count from retirement on.
    assert years(@plan, 2029) == [
             {2026, 150, false},
             {2027, 250, false},
             {2028, 350, false},
             {2029, 250, false},
             {2030, 150, false}
           ]

    assert years(@plan, 2027) == [
             {2026, 150, false},
             {2027, 30, false},
             {2028, 0, true},
             {2029, 0, false},
             {2030, 0, false}
           ]

    assert RetirementSimulation.earliest_retirement_year(@plan, 0.9) == 2029
  end

  test "savings between two year ends, and spending less until and after retirement" do
    years = RetirementSimulation.years(@plan, 2029)
    assert RetirementSimulation.value_on(@plan, years, @plan.as_of) == 100
    assert_in_delta RetirementSimulation.value_on(@plan, years, ~D[2026-10-01]), 125, 0.5
    assert_in_delta RetirementSimulation.value_on(@plan, years, ~D[2027-07-02]), 200, 0.5

    # 100 + 80, then 160 a year, and living costs of 60.
    changed = RetirementSimulation.spend_less(@plan, 60.0)
    assert years(changed, 2027) |> Enum.take(2) == [{2026, 180, false}, {2027, 120, false}]
    assert RetirementSimulation.earliest_retirement_year(changed, 0.9) == 2028
  end

  test "returns and prices compound from today, and don't change what's worth the same" do
    plan = %{@plan | annual_return: 0.05, inflation: 0.05, yearly_savings: 0.0, streams: []}

    for year <- RetirementSimulation.years(plan, 2030) do
      assert_in_delta year.value_in_todays_money, 100, 0.001
    end
  end

  defp years(plan, retirement_year) do
    for year <- RetirementSimulation.years(plan, retirement_year),
        do: {year.year, round(year.value), year.runs_out}
  end
end
