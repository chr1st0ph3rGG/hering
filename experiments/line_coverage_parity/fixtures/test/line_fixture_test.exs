defmodule LineFixtureTest do
  use ExUnit.Case, async: false

  alias LineFixture.{
    CaseGuards,
    CompileTime,
    MacroGenerated,
    MultiModulesA,
    MultiModulesB,
    MultilineConditions,
    Nested,
    SameLine,
    ShortCircuitExceptions
  }

  test "plain baseline values across fixture categories" do
    assert SameLine.both(1) == 5
    assert SameLine.two_clauses_on_one_line(1) == 2
    assert SameLine.two_clauses_on_one_line(:x) == :other

    assert MultilineConditions.classify(1, 1) == :both_positive
    assert MultilineConditions.classify(-1, 0) == :negative
    assert MultilineConditions.classify(0, 0) == :other

    assert CaseGuards.pick(11) == :large
    assert CaseGuards.pick(0) == :zero
    assert CaseGuards.pick(-1) == :negative
    assert CaseGuards.pick(1) == :small
    assert CaseGuards.pick("other") == :unsupported

    assert ShortCircuitExceptions.short_and(true, false) == :and_done
    assert ShortCircuitExceptions.short_and_false() == :and_done
    assert ShortCircuitExceptions.short_or(true, false) == :or_done
    assert ShortCircuitExceptions.short_or_true() == :or_done
    assert ShortCircuitExceptions.short_or(false, true) == :or_done
    assert ShortCircuitExceptions.safe_div(4, 2) == {:ok, 2}
    assert ShortCircuitExceptions.safe_div(1, 0) == :division_by_zero

    assert MacroGenerated.generated(2) == 6
    assert MacroGenerated.runtime_loop(3) == :done

    item = %Nested.Item{name: "n", count: 2}
    assert Nested.Item.label(item) == "n"
    assert Nested.Protocol.describe(item) == "item:n:2"

    assert CompileTime.Consumer.compiled_value() == :compiled_value
    assert CompileTime.Consumer.hook_value() == :from_hook

    assert MultiModulesA.value() == :a
    assert MultiModulesB.value() == :b
  end

  test "concurrent joined writers preserve expected values" do
    results =
      1..4
      |> Enum.map(fn offset ->
        Task.async(fn ->
          for index <- 1..25 do
            {CaseGuards.pick(index + offset), ShortCircuitExceptions.safe_div(index + offset, 1)}
          end
        end)
      end)
      |> Enum.flat_map(fn task -> Task.await(task, 30_000) end)

    assert length(results) == 100
    assert Enum.all?(results, fn {picked, divided} ->
             is_atom(picked) and match?({:ok, _value}, divided)
           end)
  end

  @tag :selected
  test "selected test executes without the rest of the suite" do
    assert SameLine.both(2) == 7
  end

  test "unused module remains uncalled" do
    assert Code.ensure_loaded?(LineFixture.Unused)
  end
end
