defmodule Hering.InstrumenterTest do
  use ExUnit.Case, async: false

  alias Hering.{Gate, Report, Runtime, Session}

  @fixture "harness/fixtures/decisions.ex"

  defp fixture_source, do: File.read!(@fixture)

  defp branch_hits(report) do
    report["sites"]
    |> Enum.filter(&(&1["kind"] == "branch"))
    |> Map.new(fn site -> {{site["line"], site["column"], site["outcome"]}, site["hits"]} end)
  end

  describe "decisions fixture inventory" do
    test "contains all branch outcomes with zero hits before execution" do
      {:ok, session} = Session.start_source(fixture_source(), @fixture)

      try do
        branch_sites = Enum.filter(session.sites, &(&1["kind"] == "branch"))
        assert length(branch_sites) == 4

        expected =
          MapSet.new([
            {8, 5, "then"},
            {8, 5, "else"},
            {12, 10, "evaluated"},
            {12, 10, "skipped"}
          ])

        actual =
          branch_sites
          |> Enum.map(fn s -> {s["line"], s["column"], s["outcome"]} end)
          |> MapSet.new()

        assert actual == expected
        assert Enum.all?(session.sites, &(&1["hits"] == 0))

        ids = Enum.map(session.sites, & &1["id"])
        assert Enum.all?(ids, &is_binary/1)
        assert length(Enum.uniq(ids)) == length(ids)

        runtime_ids = Enum.map(Enum.reject(session.sites, &(&1["kind"] == "line")), & &1["id"])
        assert Runtime.snapshot(session.run) == Map.new(runtime_ids, &{&1, 0})

        assert session.unsupported ==
                 [
                   %{
                     "kind" => "condition",
                     "line" => 12,
                     "column" => 14,
                     "file" => @fixture,
                     "reason" =>
                       "tail-position condition result is not instrumented; reported unsupported"
                   }
                 ]
      after
        Session.stop(session)
      end
    end

    test "records exact branch hits for all four scenarios" do
      cases = [
        {"then", "yes",
         %{
           {8, 5, "then"} => 1,
           {8, 5, "else"} => 0,
           {12, 10, "evaluated"} => 0,
           {12, 10, "skipped"} => 0
         }},
        {"else", "no",
         %{
           {8, 5, "then"} => 0,
           {8, 5, "else"} => 1,
           {12, 10, "evaluated"} => 0,
           {12, 10, "skipped"} => 0
         }},
        {"short_skip", false,
         %{
           {8, 5, "then"} => 0,
           {8, 5, "else"} => 0,
           {12, 10, "evaluated"} => 0,
           {12, 10, "skipped"} => 1
         }},
        {"short_eval", true,
         %{
           {8, 5, "then"} => 0,
           {8, 5, "else"} => 0,
           {12, 10, "evaluated"} => 1,
           {12, 10, "skipped"} => 0
         }}
      ]

      for {scenario, expected_result, expected_hits} <- cases do
        assert {:ok, report} = Session.run_fixture(@fixture, scenario)
        assert report["result"] === expected_result
        assert report["schema_version"] == 1
        assert report["files"] == [Report.file(@fixture, fixture_source())]
        assert report["excluded"] == []

        assert branch_hits(report) == expected_hits

        covered = Enum.count(expected_hits, fn {_k, v} -> v > 0 end)

        assert report["summary"]["branch"] == %{
                 "covered" => covered,
                 "total" => 4,
                 "percent" => 100 * covered / 4
               }

        expected_condition_covered = 1

        assert report["summary"]["condition"] == %{
                 "covered" => expected_condition_covered,
                 "total" => 4,
                 "percent" => 100 * expected_condition_covered / 4
               }

        assert [%{"kind" => "condition", "line" => 12, "column" => 14}] =
                 report["unsupported"]
      end
    end

    test "two clean runs produce identical reports and inventory" do
      assert {:ok, first} = Session.run_fixture(@fixture, "short_eval")
      assert {:ok, second} = Session.run_fixture(@fixture, "short_eval")
      assert first == second

      {:ok, s1} = Session.start_source(fixture_source(), @fixture)
      ids1 = Enum.map(s1.sites, & &1["id"])
      Session.stop(s1)

      {:ok, s2} = Session.start_source(fixture_source(), @fixture)
      ids2 = Enum.map(s2.sites, & &1["id"])
      Session.stop(s2)

      assert ids1 == ids2
    end

    test "reports missing files and unknown scenarios as errors" do
      assert {:error, _} = Session.run_fixture("harness/fixtures/missing.ex", "then")
      assert {:error, _} = Session.run_fixture(@fixture, "no_such_scenario")
    end
  end

  describe "differential semantics" do
    test "short-circuit right operand runs only when evaluated and only once" do
      source = """
      defmodule HeringTestFixtures.SideEffect do
        def run_and(flag), do: flag and notify(:rhs_and)
        def run_or(flag), do: flag or notify(:rhs_or)

        defp notify(tag) do
          send(self(), tag)
          true
        end
      end
      """

      {:ok, session} = Session.start_source(source, "test/fixtures/side_effect.ex")

      try do
        assert apply(session.module, :run_and, [false]) === false
        refute_received :rhs_and

        assert apply(session.module, :run_and, [true]) === true
        assert_received :rhs_and
        refute_received :rhs_and

        assert apply(session.module, :run_or, [true]) === true
        refute_received :rhs_or

        assert apply(session.module, :run_or, [false]) === true
        assert_received :rhs_or
        refute_received :rhs_or
      after
        Session.stop(session)
      end
    end

    test "left operand is evaluated exactly once" do
      source = """
      defmodule HeringTestFixtures.LeftOnce do
        def run(flag), do: probe(flag) and true

        defp probe(flag) do
          send(self(), {:probe, flag})
          flag
        end
      end
      """

      {:ok, session} = Session.start_source(source, "test/fixtures/left_once.ex")

      try do
        assert apply(session.module, :run, [true]) === true
        assert_received {:probe, true}
        refute_received {:probe, _}

        assert apply(session.module, :run, [false]) === false
        assert_received {:probe, false}
        refute_received {:probe, _}
      after
        Session.stop(session)
      end
    end

    test "non-boolean left operand preserves BadBooleanError and skips the right side" do
      source = """
      defmodule HeringTestFixtures.StrictOperand do
        def run_and(value), do: value and notify()
        def run_or(value), do: value or notify()

        defp notify do
          send(self(), :rhs_ran)
          true
        end
      end
      """

      {:ok, session} = Session.start_source(source, "test/fixtures/strict_operand.ex")

      try do
        and_message = exception_message(fn -> 1 and true end)
        or_message = exception_message(fn -> 1 or false end)

        assert exception_message(fn -> apply(session.module, :run_and, [1]) end) == and_message
        refute_received :rhs_ran

        assert exception_message(fn -> apply(session.module, :run_or, [1]) end) == or_message
        refute_received :rhs_ran

        assert_raise BadBooleanError, and_message, fn ->
          apply(session.module, :run_and, [1])
        end
      after
        Session.stop(session)
      end
    end

    test "exceptions from the right operand propagate unchanged" do
      source = """
      defmodule HeringTestFixtures.RhsRaise do
        def run(flag), do: flag and boom()
        defp boom, do: raise "rhs exploded"
      end
      """

      {:ok, session} = Session.start_source(source, "test/fixtures/rhs_raise.ex")

      try do
        assert apply(session.module, :run, [false]) === false

        assert_raise RuntimeError, "rhs exploded", fn ->
          apply(session.module, :run, [true])
        end
      after
        Session.stop(session)
      end
    end

    test "if keeps truthiness, missing else yields nil and records hits" do
      source = """
      defmodule HeringTestFixtures.IfTruthy do
        def run(value), do: if(value, do: :yes)
      end
      """

      {:ok, session} = Session.start_source(source, "test/fixtures/if_truthy.ex")

      try do
        assert apply(session.module, :run, [false]) === nil
        assert apply(session.module, :run, [nil]) === nil
        assert apply(session.module, :run, [0]) === :yes
        assert apply(session.module, :run, [""]) === :yes
      after
        Session.stop(session)
      end
    end

    test "or keeps truthy short-circuit result and non-boolean right values" do
      source = """
      defmodule HeringTestFixtures.NonBooleanRhs do
        def run(value), do: value or 42
        def run_and(value), do: value and 42
      end
      """

      {:ok, session} = Session.start_source(source, "test/fixtures/non_boolean_rhs.ex")

      try do
        assert apply(session.module, :run, [true]) === true
        assert apply(session.module, :run, [false]) === 42
        assert apply(session.module, :run_and, [true]) === 42
        assert apply(session.module, :run_and, [false]) === false
      after
        Session.stop(session)
      end
    end
  end

  defp exception_message(fun) do
    fun.()
    flunk("expected an exception")
  rescue
    exception -> Exception.message(exception)
  end

  describe "explicit per-metric completeness evidence" do
    test "clean accepted subset reports complete per metric in inventory and report" do
      source = """
      defmodule HeringCompleteness.Clean do
        def run(flag), do: if(flag, do: :yes, else: :no)
      end
      """

      assert {:ok, inventory} =
               Hering.Instrumenter.inventory(source, "test/fixtures/completeness_clean.ex")

      complete = Map.new(~w(line statement function branch condition), &{&1, "complete"})
      assert inventory["completeness"] == complete

      {:ok, session} = Session.start_source(source, "test/fixtures/completeness_clean.ex")

      try do
        assert apply(session.module, :run, [true]) === :yes
        {:ok, report} = Session.finish(session, :manual)
        assert report["completeness"] == complete

        assert {:ok, result} =
                 Gate.evaluate(report, %{
                   required: ~w(line statement function branch condition),
                   thresholds: %{},
                   strict_unsupported: true,
                   allow_zero_denominator: true
                 })

        assert result["passed"] == true
      after
        Session.stop(session)
      end
    end

    test "unsupported guards make only the affected metric incomplete" do
      source = """
      defmodule HeringCompleteness.Guard do
        def classify(x) when is_integer(x), do: x
      end
      """

      assert {:ok, inventory} =
               Hering.Instrumenter.inventory(source, "test/fixtures/completeness_guard.ex")

      completeness = inventory["completeness"]
      assert completeness["condition"] == "incomplete"
      assert completeness["line"] == "complete"
      assert completeness["statement"] == "complete"
      assert completeness["function"] == "complete"
      assert completeness["branch"] == "complete"
    end

    test "unknown external macro context leaves AST untouched and reports unknown/unsupported" do
      source = """
      defmodule HeringCompleteness.UnknownMacro do
        require HeringCtxFixtures.NotLoadedMacro

        def run(flag) do
          HeringCtxFixtures.NotLoadedMacro.raw(if flag, do: :yes, else: :no)
        end
      end
      """

      assert {:ok, inventory} =
               Hering.Instrumenter.inventory(source, "test/fixtures/unknown_macro.ex")

      assert Enum.filter(inventory["sites"], &(&1["kind"] in ["branch", "condition"])) == []
      assert inventory["completeness"]["branch"] == "unknown"
      assert inventory["completeness"]["condition"] == "unknown"
      assert inventory["completeness"]["line"] == "complete"
      assert inventory["completeness"]["statement"] == "complete"
      assert inventory["completeness"]["function"] == "complete"

      entries = Enum.filter(inventory["unsupported"], &(&1["line"] == 5))
      assert Enum.any?(entries, &(&1["kind"] == "branch" and &1["reason"] =~ "unknown"))
      assert Enum.any?(entries, &(&1["kind"] == "condition" and &1["reason"] =~ "unknown"))

      assert {:error, {:unsupported, _}} =
               Session.start_source(source, "test/fixtures/unknown_macro.ex", strict: true)

      report =
        Report.build(
          [Report.file("test/fixtures/unknown_macro.ex", source)],
          inventory["sites"],
          inventory["unsupported"],
          [],
          inventory["completeness"]
        )

      assert {:error, gate} =
               Gate.evaluate(report, %{
                 required: ~w(line statement function branch condition),
                 thresholds: %{},
                 strict_unsupported: true,
                 allow_zero_denominator: true
               })

      assert gate["passed"] == false

      assert Enum.any?(gate["failures"], &(&1["metric"] in ["branch", "condition"]))
    end
  end
end
