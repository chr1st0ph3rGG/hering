defmodule Hering.DecisionTest do
  use ExUnit.Case, async: false

  alias Hering.{Instrumenter, Session}

  @unless_source """
  defmodule HeringDecision.UnlessFlow do
    def run(flag) do
      unless flag do
        :do_branch
      else
        :else_branch
      end
    end
  end
  """

  @case_source """
  defmodule HeringDecision.CaseFlow do
    def run(x) do
      case x do
        1 -> :one
        2 -> :two
        _ -> :other
      end
    end
  end
  """

  @cond_source """
  defmodule HeringDecision.CondFlow do
    def run(a, b) do
      cond do
        a -> :a
        b -> :b
        true -> :default
      end
    end
  end
  """

  @with_source """
  defmodule HeringDecision.WithFlow do
    def run(input) do
      with {:ok, value} <- fetch(input),
           doubled <- value * 2 do
        doubled
      else
        :error -> :failed
      end
    end

    defp fetch(:ok), do: {:ok, 21}
    defp fetch(_), do: :error
  end
  """

  @truthy_source """
  defmodule HeringDecision.TruthyOps do
    def band(a, b), do: _ = a && b
    def bor(a, b), do: _ = a || b
    def lazy(a), do: _ = a || boom()
    defp boom, do: raise "rhs"
  end
  """

  @strict_source """
  defmodule HeringDecision.StrictOps do
    def band(a, b), do: _ = a and b
    def bor(a, b), do: _ = a or b
  end
  """

  @strict_lazy_source """
  defmodule HeringDecision.StrictLazy do
    def run_and(a), do: _ = a and boom()
    def run_or(a), do: _ = a or boom()
    defp boom, do: raise "rhs"
  end
  """

  defp run_capture(source, file, fun) do
    {:ok, session} = Session.start_source(source, file)

    try do
      result = fun.(session.module)
      {:ok, report} = Session.finish(session, :manual)
      {result, report}
    rescue
      exception ->
        Session.stop(session)
        reraise exception, __STACKTRACE__
    end
  end

  defp run_once(source, file, fun) do
    {_result, report} = run_capture(source, file, fun)
    report
  end

  defp outcomes(report, kind) do
    Map.new(
      Enum.filter(report["sites"], &(&1["kind"] == kind)),
      &{{&1["line"], &1["column"], &1["outcome"]}, &1["hits"]}
    )
  end

  defp line_hits(report, kind, line) do
    report["sites"]
    |> Enum.filter(&(&1["kind"] == kind and &1["line"] == line))
    |> Enum.map(& &1["hits"])
    |> Enum.sum()
  end

  defp exception_message(fun) do
    fun.()
    flunk("expected an exception")
  rescue
    exception -> Exception.message(exception)
  end

  describe "unless" do
    test "inventory records then/else decisions and condition sites at the unless span" do
      assert {:ok, inventory} = Instrumenter.inventory(@unless_source, "test/fixtures/unless.ex")
      assert inventory["unsupported"] == []

      assert outcomes(inventory, "branch") == %{
               {3, 5, "then"} => 0,
               {3, 5, "else"} => 0
             }

      assert outcomes(inventory, "condition") == %{
               {3, 12, "true"} => 0,
               {3, 12, "false"} => 0
             }
    end

    test "falsy condition records then outcome, truthy records else outcome" do
      {result, report} =
        run_capture(@unless_source, "test/fixtures/unless.ex", fn mod ->
          mod.run(false)
        end)

      assert result === :do_branch
      assert outcomes(report, "branch")[{3, 5, "then"}] == 1
      assert outcomes(report, "branch")[{3, 5, "else"}] == 0
      assert outcomes(report, "condition")[{3, 12, "false"}] == 1
      assert outcomes(report, "condition")[{3, 12, "true"}] == 0
      assert line_hits(report, "statement", 4) == 1
      assert line_hits(report, "statement", 6) == 0

      {result, report} =
        run_capture(@unless_source, "test/fixtures/unless.ex", fn mod ->
          mod.run(true)
        end)

      assert result === :else_branch
      assert outcomes(report, "branch")[{3, 5, "then"}] == 0
      assert outcomes(report, "branch")[{3, 5, "else"}] == 1
      assert outcomes(report, "condition")[{3, 12, "true"}] == 1
      assert outcomes(report, "condition")[{3, 12, "false"}] == 0
      assert line_hits(report, "statement", 4) == 0
      assert line_hits(report, "statement", 6) == 1
    end

    test "unless without else returns nil for truthy conditions" do
      source = """
      defmodule HeringDecision.UnlessNoElse do
        def run(flag), do: unless(flag, do: :ran)
      end
      """

      {result, _report} =
        run_capture(source, "test/fixtures/unless_no_else.ex", fn mod -> mod.run(true) end)

      assert result === nil

      {result, _report} =
        run_capture(source, "test/fixtures/unless_no_else.ex", fn mod -> mod.run(false) end)

      assert result === :ran
    end
  end

  describe "case" do
    test "one selected branch site per clause at the arrow span; unselected clauses stay zero" do
      assert {:ok, inventory} = Instrumenter.inventory(@case_source, "test/fixtures/case.ex")

      assert outcomes(inventory, "branch") == %{
               {4, 9, "selected"} => 0,
               {5, 9, "selected"} => 0,
               {6, 9, "selected"} => 0
             }

      for {input, expected_result, selected_line} <- [{1, :one, 4}, {2, :two, 5}, {9, :other, 6}] do
        {result, report} =
          run_capture(@case_source, "test/fixtures/case.ex", fn mod -> mod.run(input) end)

        assert result === expected_result

        for line <- [4, 5, 6] do
          expected_hits = if line == selected_line, do: 1, else: 0
          assert outcomes(report, "branch")[{line, 9, "selected"}] == expected_hits
        end

        assert line_hits(report, "statement", selected_line) == 1
      end
    end

    test "case clause errors are preserved when no clause matches" do
      source = """
      defmodule HeringDecision.CaseNoMatch do
        def run(x) do
          case x do
            1 -> :one
          end
        end
      end
      """

      baseline =
        exception_message(fn ->
          case 2 do
            1 -> :one
          end
        end)

      {report, message} =
        try do
          run_once(source, "test/fixtures/case_no_match.ex", fn mod -> mod.run(2) end)
          flunk("expected CaseClauseError")
        rescue
          error ->
            assert error.__struct__ == CaseClauseError
            {nil, Exception.message(error)}
        end

      assert message == baseline
      assert report == nil
    end
  end

  describe "cond" do
    test "conditions run in order and only the selected clause records its branch" do
      assert {:ok, inventory} = Instrumenter.inventory(@cond_source, "test/fixtures/cond.ex")

      assert outcomes(inventory, "branch") == %{
               {4, 9, "selected"} => 0,
               {5, 9, "selected"} => 0,
               {6, 12, "selected"} => 0
             }

      assert outcomes(inventory, "condition") == %{
               {4, 7, "true"} => 0,
               {4, 7, "false"} => 0,
               {5, 7, "true"} => 0,
               {5, 7, "false"} => 0,
               {6, 7, "true"} => 0,
               {6, 7, "false"} => 0
             }

      {result, report} =
        run_capture(@cond_source, "test/fixtures/cond.ex", fn mod -> mod.run(true, false) end)

      assert result === :a
      assert outcomes(report, "branch")[{4, 9, "selected"}] == 1
      assert outcomes(report, "branch")[{5, 9, "selected"}] == 0
      assert outcomes(report, "branch")[{6, 12, "selected"}] == 0
      assert outcomes(report, "condition")[{4, 7, "true"}] == 1
      assert outcomes(report, "condition")[{5, 7, "false"}] == 0
      assert outcomes(report, "condition")[{6, 7, "true"}] == 0

      {result, report} =
        run_capture(@cond_source, "test/fixtures/cond.ex", fn mod -> mod.run(false, true) end)

      assert result === :b
      assert outcomes(report, "branch")[{4, 9, "selected"}] == 0
      assert outcomes(report, "branch")[{5, 9, "selected"}] == 1
      assert outcomes(report, "branch")[{6, 12, "selected"}] == 0
      assert outcomes(report, "condition")[{4, 7, "false"}] == 1
      assert outcomes(report, "condition")[{5, 7, "true"}] == 1
      assert outcomes(report, "condition")[{6, 7, "true"}] == 0

      {result, report} =
        run_capture(@cond_source, "test/fixtures/cond.ex", fn mod -> mod.run(false, false) end)

      assert result === :default
      assert outcomes(report, "branch")[{4, 9, "selected"}] == 0
      assert outcomes(report, "branch")[{5, 9, "selected"}] == 0
      assert outcomes(report, "branch")[{6, 12, "selected"}] == 1
      assert outcomes(report, "condition")[{4, 7, "false"}] == 1
      assert outcomes(report, "condition")[{5, 7, "false"}] == 1
      assert outcomes(report, "condition")[{6, 7, "true"}] == 1
    end

    test "cond with no truthy clause preserves CondClauseError" do
      source = """
      defmodule HeringDecision.CondFail do
        def run(x) do
          cond do
            x -> :x
          end
        end
      end
      """

      baseline =
        exception_message(fn ->
          flag = Process.get(:hering_missing_flag)

          cond do
            flag -> :x
          end
        end)

      message =
        try do
          run_once(source, "test/fixtures/cond_fail.ex", fn mod -> mod.run(false) end)
          flunk("expected CondClauseError")
        rescue
          error ->
            assert error.__struct__ == CondClauseError
            Exception.message(error)
        end

      assert message == baseline
    end
  end

  describe "with" do
    test "with decisions are reported as unsupported, behaviour and nested statements are preserved" do
      assert {:ok, inventory} = Instrumenter.inventory(@with_source, "test/fixtures/with.ex")
      assert outcomes(inventory, "branch") == %{}

      assert [unsupported] = inventory["unsupported"]
      assert unsupported["kind"] == "branch"
      assert unsupported["line"] == 3
      assert unsupported["column"] == 5
      assert unsupported["reason"] =~ "with"

      {result, report} =
        run_capture(@with_source, "test/fixtures/with.ex", fn mod -> mod.run(:ok) end)

      assert result === 42
      assert outcomes(report, "branch") == %{}
      assert report["unsupported"] == inventory["unsupported"]
      assert line_hits(report, "statement", 5) == 1
      assert line_hits(report, "statement", 7) == 0

      {result, report} =
        run_capture(@with_source, "test/fixtures/with.ex", fn mod -> mod.run(:error) end)

      assert result === :failed
      assert line_hits(report, "statement", 5) == 0
      assert line_hits(report, "statement", 7) == 1
    end
  end

  describe "truthy && and ||" do
    test "inventory has branch and condition sites at the operator operands" do
      assert {:ok, inventory} = Instrumenter.inventory(@truthy_source, "test/fixtures/truthy.ex")

      assert Map.take(outcomes(inventory, "branch"), [
               {2, 29, "evaluated"},
               {2, 29, "skipped"},
               {3, 28, "evaluated"},
               {3, 28, "skipped"}
             ]) == %{
               {2, 29, "evaluated"} => 0,
               {2, 29, "skipped"} => 0,
               {3, 28, "evaluated"} => 0,
               {3, 28, "skipped"} => 0
             }

      conds = outcomes(inventory, "condition")

      for key <- [
            {2, 27, "true"},
            {2, 27, "false"},
            {2, 32, "true"},
            {2, 32, "false"},
            {3, 26, "true"},
            {3, 26, "false"},
            {3, 31, "true"},
            {3, 31, "false"}
          ] do
        assert conds[key] == 0
      end
    end

    test "&& scopes for (false,true), (true,false), (true,true) and truthy values" do
      {result, report} =
        run_capture(@truthy_source, "test/fixtures/truthy.ex", fn mod ->
          mod.band(false, true)
        end)

      assert result === false
      assert outcomes(report, "branch")[{2, 29, "skipped"}] == 1
      assert outcomes(report, "branch")[{2, 29, "evaluated"}] == 0
      assert outcomes(report, "condition")[{2, 27, "false"}] == 1
      assert outcomes(report, "condition")[{2, 27, "true"}] == 0
      assert outcomes(report, "condition")[{2, 32, "true"}] == 0
      assert outcomes(report, "condition")[{2, 32, "false"}] == 0

      {result, report} =
        run_capture(@truthy_source, "test/fixtures/truthy.ex", fn mod ->
          mod.band(true, false)
        end)

      assert result === false
      assert outcomes(report, "branch")[{2, 29, "evaluated"}] == 1
      assert outcomes(report, "branch")[{2, 29, "skipped"}] == 0
      assert outcomes(report, "condition")[{2, 27, "true"}] == 1
      assert outcomes(report, "condition")[{2, 32, "false"}] == 1

      {result, report} =
        run_capture(@truthy_source, "test/fixtures/truthy.ex", fn mod ->
          mod.band(true, true)
        end)

      assert result === true
      assert outcomes(report, "branch")[{2, 29, "evaluated"}] == 1
      assert outcomes(report, "condition")[{2, 27, "true"}] == 1
      assert outcomes(report, "condition")[{2, 32, "true"}] == 1

      {result, report} =
        run_capture(@truthy_source, "test/fixtures/truthy.ex", fn mod ->
          mod.band(0, 5)
        end)

      assert result === 5
      assert outcomes(report, "condition")[{2, 27, "true"}] == 1
      assert outcomes(report, "condition")[{2, 32, "true"}] == 1

      {result, report} =
        run_capture(@truthy_source, "test/fixtures/truthy.ex", fn mod ->
          mod.band(nil, 7)
        end)

      assert result === nil
      assert outcomes(report, "branch")[{2, 29, "skipped"}] == 1
      assert outcomes(report, "condition")[{2, 27, "false"}] == 1
      assert outcomes(report, "condition")[{2, 32, "true"}] == 0
      assert outcomes(report, "condition")[{2, 32, "false"}] == 0
    end

    test "|| preserves the truthy left value and short-circuits on it" do
      {result, report} =
        run_capture(@truthy_source, "test/fixtures/truthy.ex", fn mod -> mod.bor(0, 5) end)

      assert result === 0
      assert outcomes(report, "branch")[{3, 28, "skipped"}] == 1
      assert outcomes(report, "branch")[{3, 28, "evaluated"}] == 0
      assert outcomes(report, "condition")[{3, 26, "true"}] == 1
      assert outcomes(report, "condition")[{3, 31, "true"}] == 0

      {result, report} =
        run_capture(@truthy_source, "test/fixtures/truthy.ex", fn mod -> mod.bor(nil, 5) end)

      assert result === 5
      assert outcomes(report, "branch")[{3, 28, "evaluated"}] == 1
      assert outcomes(report, "branch")[{3, 28, "skipped"}] == 0
      assert outcomes(report, "condition")[{3, 26, "false"}] == 1
      assert outcomes(report, "condition")[{3, 31, "true"}] == 1

      {result, report} =
        run_capture(@truthy_source, "test/fixtures/truthy.ex", fn mod -> mod.bor(false, nil) end)

      assert result === nil
      assert outcomes(report, "branch")[{3, 28, "evaluated"}] == 1
      assert outcomes(report, "condition")[{3, 26, "false"}] == 1
      assert outcomes(report, "condition")[{3, 31, "false"}] == 1

      {result, _report} =
        run_capture(@truthy_source, "test/fixtures/truthy.ex", fn mod -> mod.lazy(:value) end)

      assert result === :value

      baseline = exception_message(fn -> false || raise("rhs") end)

      message =
        try do
          run_once(@truthy_source, "test/fixtures/truthy.ex", fn mod -> mod.lazy(false) end)
          flunk("expected an exception")
        rescue
          error -> Exception.message(error)
        end

      assert message == baseline
    end
  end

  describe "strict and/or" do
    test "condition outcomes for both operands and branch outcomes" do
      {result, report} =
        run_capture(@strict_source, "test/fixtures/strict.ex", fn mod ->
          mod.band(true, false)
        end)

      assert result === false
      assert outcomes(report, "branch")[{2, 29, "evaluated"}] == 1
      assert outcomes(report, "branch")[{2, 29, "skipped"}] == 0
      assert outcomes(report, "condition")[{2, 27, "true"}] == 1
      assert outcomes(report, "condition")[{2, 33, "false"}] == 1

      {result, report} =
        run_capture(@strict_source, "test/fixtures/strict.ex", fn mod ->
          mod.band(false, true)
        end)

      assert result === false
      assert outcomes(report, "branch")[{2, 29, "skipped"}] == 1
      assert outcomes(report, "branch")[{2, 29, "evaluated"}] == 0
      assert outcomes(report, "condition")[{2, 27, "false"}] == 1
      assert outcomes(report, "condition")[{2, 33, "true"}] == 0
      assert outcomes(report, "condition")[{2, 33, "false"}] == 0

      {result, report} =
        run_capture(@strict_source, "test/fixtures/strict.ex", fn mod -> mod.band(true, 5) end)

      assert result === 5
      assert outcomes(report, "condition")[{2, 27, "true"}] == 1
      assert outcomes(report, "condition")[{2, 33, "true"}] == 1

      {result, report} =
        run_capture(@strict_source, "test/fixtures/strict.ex", fn mod ->
          mod.bor(false, nil)
        end)

      assert result === nil
      assert outcomes(report, "branch")[{3, 28, "evaluated"}] == 1
      assert outcomes(report, "condition")[{3, 26, "false"}] == 1
      assert outcomes(report, "condition")[{3, 31, "false"}] == 1
    end

    test "non-boolean left operand preserves BadBooleanError without recorded outcomes" do
      baseline = exception_message(fn -> 1 and true end)

      {report, message} =
        try do
          run_capture(@strict_source, "test/fixtures/strict.ex", fn mod -> mod.band(1, true) end)
          flunk("expected BadBooleanError")
        rescue
          error ->
            assert error.__struct__ == BadBooleanError
            {nil, Exception.message(error)}
        end

      assert message == baseline
      assert report == nil

      {:ok, session} = Session.start_source(@strict_source, "test/fixtures/strict.ex")

      try do
        assert_raise BadBooleanError, baseline, fn -> apply(session.module, :band, [1, true]) end
        {:ok, report} = Session.finish(session, :manual)

        for {_key, hits} <- outcomes(report, "branch") do
          assert hits == 0
        end

        for {_key, hits} <- outcomes(report, "condition") do
          assert hits == 0
        end
      after
        Session.stop(session)
      end
    end

    test "strict short-circuit skips the right operand and propagates its exceptions" do
      {result, report} =
        run_capture(@strict_lazy_source, "test/fixtures/strict_lazy.ex", fn mod ->
          mod.run_and(false)
        end)

      assert result === false
      assert outcomes(report, "branch")[{2, 29, "skipped"}] == 1
      assert outcomes(report, "condition")[{2, 27, "false"}] == 1
      assert outcomes(report, "condition")[{2, 33, "true"}] == 0
      assert outcomes(report, "condition")[{2, 33, "false"}] == 0

      {result, report} =
        run_capture(@strict_lazy_source, "test/fixtures/strict_lazy.ex", fn mod ->
          mod.run_or(true)
        end)

      assert result === true
      assert outcomes(report, "branch")[{3, 28, "skipped"}] == 1
      assert outcomes(report, "branch")[{3, 28, "evaluated"}] == 0
      assert outcomes(report, "condition")[{3, 26, "true"}] == 1

      baseline = exception_message(fn -> true and raise("rhs") end)

      message =
        try do
          run_once(@strict_lazy_source, "test/fixtures/strict_lazy.ex", fn mod ->
            mod.run_and(true)
          end)

          flunk("expected an exception")
        rescue
          error -> Exception.message(error)
        end

      assert message == baseline

      message =
        try do
          run_once(@strict_lazy_source, "test/fixtures/strict_lazy.ex", fn mod ->
            mod.run_or(false)
          end)

          flunk("expected an exception")
        rescue
          error -> Exception.message(error)
        end

      assert message == baseline
    end
  end

  describe "piped and qualified decisions" do
    test "piped_if_has_branch_inventory records both branch outcomes and executes correctly" do
      source = """
      defmodule HeringDecision.PipedIf do
        def run(flag) do
          flag |> if(do: :yes, else: :no)
        end
      end
      """

      assert {:ok, inventory} = Instrumenter.inventory(source, "test/fixtures/piped_if.ex")

      assert outcomes(inventory, "branch") == %{
               {3, 13, "then"} => 0,
               {3, 13, "else"} => 0
             }

      assert outcomes(inventory, "condition") == %{
               {3, 5, "true"} => 0,
               {3, 5, "false"} => 0
             }

      assert inventory["unsupported"] == []

      {result, report} =
        run_capture(source, "test/fixtures/piped_if.ex", fn mod -> mod.run(true) end)

      assert result === :yes
      assert outcomes(report, "branch")[{3, 13, "then"}] == 1
      assert outcomes(report, "branch")[{3, 13, "else"}] == 0
      assert outcomes(report, "condition")[{3, 5, "true"}] == 1

      {result, report} =
        run_capture(source, "test/fixtures/piped_if.ex", fn mod -> mod.run(false) end)

      assert result === :no
      assert outcomes(report, "branch")[{3, 13, "then"}] == 0
      assert outcomes(report, "branch")[{3, 13, "else"}] == 1
      assert outcomes(report, "condition")[{3, 5, "false"}] == 1
    end

    test "qualified Kernel.if and piped Kernel.if have branch inventory and baseline parity" do
      source = """
      defmodule HeringDecision.QualifiedIf do
        def direct(flag), do: Kernel.if(flag, do: :direct_yes, else: :direct_no)
        def piped(flag), do: flag |> Kernel.if(do: :piped_yes, else: :piped_no)
      end
      """

      assert {:ok, inventory} = Instrumenter.inventory(source, "test/fixtures/qualified_if.ex")
      assert inventory["unsupported"] == []

      assert outcomes(inventory, "branch") == %{
               {2, 32, "then"} => 0,
               {2, 32, "else"} => 0,
               {3, 39, "then"} => 0,
               {3, 39, "else"} => 0
             }

      {result, report} =
        run_capture(source, "test/fixtures/qualified_if.ex", fn mod -> mod.direct(true) end)

      assert result === :direct_yes
      assert outcomes(report, "branch")[{2, 32, "then"}] == 1
      assert outcomes(report, "branch")[{2, 32, "else"}] == 0

      {result, report} =
        run_capture(source, "test/fixtures/qualified_if.ex", fn mod -> mod.piped(false) end)

      assert result === :piped_no
      assert outcomes(report, "branch")[{3, 39, "then"}] == 0
      assert outcomes(report, "branch")[{3, 39, "else"}] == 1
    end
  end

  describe "tail-position decisions" do
    @tail_source """
    defmodule HeringDecision.TailBoolean do
      def loop(n), do: n > 0 && loop(n - 1)
      def measure(n) do
        x = n > 0 && n < 10
        x
      end
    end
    """

    test "tail right condition is explicitly unsupported while branch and non-tail conditions stay measurable" do
      {_result, report} =
        run_capture(@tail_source, "test/fixtures/tail_decision.ex", fn mod ->
          {mod.loop(0), mod.measure(5)}
        end)

      hits = fn kind, line, outcome ->
        report["sites"]
        |> Enum.filter(&(&1["kind"] == kind and &1["line"] == line and &1["outcome"] == outcome))
        |> Enum.map(& &1["hits"])
        |> Enum.sum()
      end

      assert hits.("branch", 2, "evaluated") == 0
      assert hits.("branch", 2, "skipped") == 1
      assert hits.("condition", 2, "true") == 0
      assert hits.("condition", 2, "false") == 1

      assert Enum.filter(report["sites"], &(&1["kind"] == "condition" and &1["line"] == 2))
             |> length() == 2

      assert hits.("branch", 4, "evaluated") == 1
      assert hits.("branch", 4, "skipped") == 0
      assert hits.("condition", 4, "true") == 2
      assert hits.("condition", 4, "false") == 0

      assert Enum.map(
               Enum.filter(report["unsupported"], &(&1["kind"] == "condition")),
               &{&1["line"], &1["reason"] =~ "tail-position"}
             ) == [{2, true}]

      assert report["completeness"]["condition"] == "incomplete"
      assert report["completeness"]["branch"] == "complete"

      assert {:error, {:unsupported, [entry]}} =
               Session.start_source(@tail_source, "test/fixtures/tail_decision.ex", strict: true)

      assert entry["kind"] == "condition" and entry["line"] == 2
    end
  end
end
