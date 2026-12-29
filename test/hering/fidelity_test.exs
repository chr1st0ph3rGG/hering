defmodule HeringCtxFixtures.FuncSame do
  def same(value), do: {:function, value}
end

defmodule HeringCtxFixtures.MacroSame do
  defmacro same(value) do
    quote do
      {:macro, unquote(value)}
    end
  end
end

defmodule HeringCtxFixtures.InspectingDsl do
  defmacro raw(ast, opts \\ []) do
    text = Macro.to_string(ast)

    quote do
      {:raw, unquote(text), unquote(opts), unquote(ast)}
    end
  end
end

defmodule HeringCtxFixtures.Shadow do
  defmodule Runtime do
    def record(_token, _id) do
      raise "shadowed Hering alias runtime called"
    end
  end

  defmodule BadBooleanError do
    def exception(_opts) do
      raise "shadowed BadBooleanError alias called"
    end
  end
end

defmodule HeringCtxFixtures.OtherKernel do
  def if(flag, opts) do
    case flag do
      value when value in [false, nil] -> Keyword.get(opts, :else)
      _ -> Keyword.get(opts, :do)
    end
  end
end

defmodule Hering.FidelityTest do
  use ExUnit.Case, async: false

  alias Hering.Session

  @guards_source """
  defmodule HeringFidelity.Guards do
    def classify(x) when is_integer(x) and x > 10, do: :big
    def classify(x) when is_integer(x), do: :small
    def classify(_x), do: :other

    def safe_elem(t) when elem(t, 0) > 5, do: :gt
    def safe_elem(_t), do: :other

    def guarded_case(x) do
      case x do
        y when is_integer(y) -> :int
        _ -> :not_int
      end
    end

    def guarded_fn(x) do
      f = fn
        y when y > 0 -> :pos
        _ -> :nonpos
      end

      f.(x)
    end
  end
  """

  @macro_source """
  defmodule HeringFidelity.MacroFlow do
    defmacro twice(expr) do
      quote do
        value = unquote(expr)
        {value, value}
      end
    end

    def run(x) do
      twice(x + 1)
    end
  end
  """

  @receive_source """
  defmodule HeringFidelity.ReceiveFlow do
    def timeout do
      receive do
        {:msg, v} -> {:got, v}
      after
        0 -> :timeout
      end
    end

    def with_message do
      send(self(), {:msg, 42})

      receive do
        {:msg, v} -> {:got, v}
      after
        10 -> :timeout
      end
    end
  end
  """

  @try_source """
  defmodule HeringFidelity.TryFlow do
    def run(kind) do
      send(self(), {:start, kind})

      result =
        try do
          attempt(kind)
        rescue
          e in ArgumentError -> {:rescued, Exception.message(e)}
        after
          send(self(), :after)
        end

      send(self(), {:result, result})
      result
    end

    defp attempt(:ok), do: :ok_value
    defp attempt(:raise), do: raise(ArgumentError, "bad arg")
    defp attempt(:throw), do: throw(:thrown_value)
  end
  """

  @tail_rec_source """
  defmodule HeringFidelity.TailRec do
    def sum(0, acc), do: acc
    def sum(n, acc), do: sum(n - 1, acc + n)
  end
  """

  @side_effects_source """
  defmodule HeringFidelity.SideEffects do
    def run do
      send(self(), {:step, 1})
      send(self(), {:step, 2})
      send(self(), {:step, 3})
      :done
    end

    def early do
      send(self(), :before_throw)
      throw({:halt, 7})
    end
  end
  """

  @defaults_source """
  defmodule HeringFidelity.Defaults do
    def run(x \\\\ length([1, 2])) do
      x
    end
  end
  """

  defp purge(module) do
    :code.purge(module)
    :code.delete(module)
    :code.purge(module)
    :ok
  end

  defp drain do
    receive do
      message -> [message | drain()]
    after
      0 -> []
    end
  end

  defp capture(fun) do
    drain()

    outcome =
      try do
        {:ok, fun.()}
      rescue
        exception -> {:raise, exception.__struct__, Exception.message(exception)}
      catch
        kind, value -> {:caught, kind, value}
      end

    {outcome, drain()}
  end

  defp baseline(source, module, fun) do
    purge(module)

    try do
      [{^module, _}] = Code.compile_string(source, "fidelity_baseline.ex")
      capture(fn -> fun.(module) end)
    after
      purge(module)
    end
  end

  defp instrumented(source, file, fun) do
    {:ok, session} = Session.start_source(source, file)

    try do
      result = capture(fn -> fun.(session.module) end)
      {:ok, report} = Session.finish(session, :manual)
      {result, report}
    after
      Session.stop(session)
    end
  end

  defp assert_same(source, file, module, fun) do
    expected = baseline(source, module, fun)
    {actual, report} = instrumented(source, file, fun)
    assert actual == expected
    report
  end

  defp unsupported_where(report, kind, substring) do
    report["unsupported"]
    |> Enum.filter(&(&1["kind"] == kind and String.contains?(&1["reason"], substring)))
    |> Enum.map(&{&1["line"], &1["column"]})
    |> Enum.sort()
  end

  defp function_hits(report) do
    Map.new(
      Enum.filter(report["sites"], &(&1["kind"] == "function")),
      &{&1["line"], &1["hits"]}
    )
  end

  defp line_statement_hits(report, line) do
    report["sites"]
    |> Enum.filter(&(&1["kind"] == "statement" and &1["line"] == line))
    |> Enum.map(& &1["hits"])
    |> Enum.sum()
  end

  defp exception_message(fun) do
    fun.()
    flunk("expected an exception")
  rescue
    exception -> Exception.message(exception)
  end

  describe "guards" do
    test "guard outcomes match baseline and guards are reported unsupported" do
      calls = [
        {& &1.classify(11), :big},
        {& &1.classify(5), :small},
        {& &1.classify(:atom), :other},
        {& &1.classify("text"), :other},
        {& &1.safe_elem({10, 0}), :gt},
        {& &1.safe_elem({1, 0}), :other},
        {& &1.guarded_case(1), :int},
        {& &1.guarded_case(:a), :not_int},
        {& &1.guarded_fn(1), :pos},
        {& &1.guarded_fn(-1), :nonpos}
      ]

      for {call, _expected_result} <- calls do
        report =
          assert_same(@guards_source, "test/fixtures/guards.ex", HeringFidelity.Guards, call)

        assert unsupported_where(report, "condition", "guard") == [
                 {2, 19},
                 {3, 19},
                 {6, 20},
                 {11, 9},
                 {18, 9}
               ]
      end

      report =
        instrumented(@guards_source, "test/fixtures/guards.ex", fn mod -> mod.classify(11) end)
        |> elem(1)

      assert function_hits(report)[2] == 1
      assert function_hits(report)[3] == 0
      assert function_hits(report)[4] == 0

      assert {:error, {:unsupported, entries}} =
               Session.start_source(@guards_source, "test/fixtures/guards.ex", strict: true)

      assert length(entries) == 5
      assert Enum.all?(entries, &(&1["kind"] == "condition" and &1["reason"] =~ "guard"))
    end

    test "guard failures that raise inside the guard fall through like baseline" do
      assert_same(@guards_source, "test/fixtures/guards.ex", HeringFidelity.Guards, fn mod ->
        mod.safe_elem(:not_a_tuple)
      end)
    end
  end

  describe "macro expansion" do
    test "behaviour matches baseline and macro definition/call are reported unsupported" do
      report1 =
        assert_same(@macro_source, "test/fixtures/macro.ex", HeringFidelity.MacroFlow, fn mod ->
          mod.run(1)
        end)

      assert unsupported_where(report1, "branch", "macro definition") == [{2, 3}]
      assert unsupported_where(report1, "branch", "macro expansion") == [{10, 5}]

      report2 =
        assert_same(@macro_source, "test/fixtures/macro.ex", HeringFidelity.MacroFlow, fn mod ->
          mod.run(-1)
        end)

      assert unsupported_where(report2, "branch", "macro") == [{2, 3}, {10, 5}]

      assert {:error, {:unsupported, entries}} =
               Session.start_source(@macro_source, "test/fixtures/macro.ex", strict: true)

      assert Enum.map(entries, &{&1["line"], &1["column"]}) |> Enum.sort() == [{2, 3}, {10, 5}]
    end
  end

  describe "receive" do
    test "timeout and message selection match baseline; receive decisions unsupported" do
      report1 =
        assert_same(
          @receive_source,
          "test/fixtures/receive.ex",
          HeringFidelity.ReceiveFlow,
          fn mod ->
            mod.timeout()
          end
        )

      assert unsupported_where(report1, "branch", "receive") == [{3, 5}, {13, 5}]

      report2 =
        assert_same(
          @receive_source,
          "test/fixtures/receive.ex",
          HeringFidelity.ReceiveFlow,
          fn mod ->
            mod.with_message()
          end
        )

      assert unsupported_where(report2, "branch", "receive") == [{3, 5}, {13, 5}]
      assert line_statement_hits(report2, 4) == 0
      assert line_statement_hits(report2, 13) == 1

      assert {:error, {:unsupported, _}} =
               Session.start_source(@receive_source, "test/fixtures/receive.ex", strict: true)
    end
  end

  describe "try/rescue/after" do
    test "values, rescued errors, throws and message order match baseline" do
      for kind <- [:ok, :raise, :throw] do
        report =
          assert_same(@try_source, "test/fixtures/try.ex", HeringFidelity.TryFlow, fn mod ->
            mod.run(kind)
          end)

        assert unsupported_where(report, "branch", "try") == [{6, 7}]
      end

      report =
        instrumented(@try_source, "test/fixtures/try.ex", fn mod -> mod.run(:ok) end) |> elem(1)

      assert line_statement_hits(report, 7) == 1
      assert line_statement_hits(report, 11) == 1
      assert function_hits(report)[18] == 1
      assert function_hits(report)[19] == 0
      assert function_hits(report)[20] == 0

      assert {:error, {:unsupported, _}} =
               Session.start_source(@try_source, "test/fixtures/try.ex", strict: true)
    end
  end

  describe "tail recursion" do
    test "100000 tail calls produce identical result and exact entry counts" do
      report =
        assert_same(
          @tail_rec_source,
          "test/fixtures/tail_rec.ex",
          HeringFidelity.TailRec,
          fn mod ->
            mod.sum(100_000, 0)
          end
        )

      assert report["unsupported"] == []
      assert function_hits(report) == %{2 => 1, 3 => 100_000}
      assert line_statement_hits(report, 2) == 1
      assert line_statement_hits(report, 3) == 100_000
    end
  end

  describe "side effects and thrown values" do
    test "message order and thrown terms match baseline" do
      report1 =
        assert_same(
          @side_effects_source,
          "test/fixtures/side_effects.ex",
          HeringFidelity.SideEffects,
          fn mod -> mod.run() end
        )

      assert report1["unsupported"] == []

      for line <- [3, 4, 5, 6] do
        assert line_statement_hits(report1, line) == 1
      end

      report2 =
        assert_same(
          @side_effects_source,
          "test/fixtures/side_effects.ex",
          HeringFidelity.SideEffects,
          fn mod -> mod.early() end
        )

      assert report2["unsupported"] == []
      assert line_statement_hits(report2, 10) == 1
      assert line_statement_hits(report2, 11) == 1
    end
  end

  describe "default arguments" do
    test "compound default expressions are reported unsupported but behaviour matches" do
      report1 =
        assert_same(
          @defaults_source,
          "test/fixtures/defaults.ex",
          HeringFidelity.Defaults,
          fn mod ->
            mod.run()
          end
        )

      assert unsupported_where(report1, "statement", "default argument") == [{2, 16}]

      report2 =
        assert_same(
          @defaults_source,
          "test/fixtures/defaults.ex",
          HeringFidelity.Defaults,
          fn mod ->
            mod.run(5)
          end
        )

      assert unsupported_where(report2, "statement", "default argument") == [{2, 16}]

      assert {:error, {:unsupported, entries}} =
               Session.start_source(@defaults_source, "test/fixtures/defaults.ex", strict: true)

      assert [{2, 16}] =
               Enum.map(entries, &{&1["line"], &1["column"]}) |> Enum.sort()
    end
  end

  describe "strict mode" do
    test "accepts the clean decisions fixture without unsupported entries" do
      assert {:ok, report} =
               Session.run_fixture("harness/fixtures/decisions.ex", "then", strict: true)

      assert report["unsupported"] == []
      assert report["result"] === "yes"
    end
  end

  describe "context-aware hygiene and macro boundaries" do
    test "generated calls and exceptions ignore user alias shadowing" do
      source = """
      defmodule HeringCtxFixtures.AliasTarget do
        alias HeringCtxFixtures.Shadow, as: Hering
        alias HeringCtxFixtures.Shadow, as: BadBooleanError

        def run(flag) do
          if flag do
            :yes
          else
            :no
          end
        end

        def strict(value), do: value and true
      end
      """

      report =
        assert_same(
          source,
          "test/fixtures/ctx_alias_shadow.ex",
          HeringCtxFixtures.AliasTarget,
          fn mod ->
            mod.run(true)
          end
        )

      assert report["unsupported"] == []

      assert Enum.any?(
               report["sites"],
               &(&1["kind"] == "branch" and &1["outcome"] == "then" and &1["hits"] == 1)
             )

      baseline_message = exception_message(fn -> 1 and true end)

      {:ok, session} = Session.start_source(source, "test/fixtures/ctx_alias_shadow_strict.ex")

      try do
        assert_raise BadBooleanError, baseline_message, fn ->
          apply(HeringCtxFixtures.AliasTarget, :strict, [1])
        end
      after
        Session.stop(session)
      end
    end

    test "alias shadowing Kernel.if resolves to the aliased function, not the builtin macro" do
      source = """
      defmodule HeringCtxFixtures.KernelAliasTarget do
        alias HeringCtxFixtures.OtherKernel, as: Kernel

        def run(flag), do: Kernel.if(flag, do: :yes, else: :no)
      end
      """

      assert {:ok, inventory} =
               Hering.Instrumenter.inventory(source, "test/fixtures/ctx_kernel_alias.ex")

      assert Enum.filter(inventory["sites"], &(&1["kind"] in ["branch", "condition"])) == []
      assert inventory["unsupported"] == []

      report =
        assert_same(
          source,
          "test/fixtures/ctx_kernel_alias.ex",
          HeringCtxFixtures.KernelAliasTarget,
          fn mod ->
            mod.run(true)
          end
        )

      assert Enum.filter(report["sites"], &(&1["kind"] in ["branch", "condition"])) == []
    end

    test "module-level compile-time if and quoted data are not runtime-instrumented" do
      source = """
      defmodule HeringCtxFixtures.ModuleLevel do
        if false do
          def unreachable, do: :never
        else
          def reachable, do: :runtime_value
        end

        def quoted do
          quote do
            if true, do: :quoted_yes, else: :quoted_no
          end
        end

        def run(flag), do: if(flag, do: :yes, else: :no)
      end
      """

      assert {:ok, inventory} =
               Hering.Instrumenter.inventory(source, "test/fixtures/ctx_module_level.ex")

      runtime_branch_lines =
        inventory["sites"]
        |> Enum.filter(&(&1["kind"] == "branch"))
        |> Enum.map(& &1["line"])
        |> Enum.uniq()

      assert runtime_branch_lines == [14]

      compile_time_unsupported =
        Enum.filter(
          inventory["unsupported"],
          &(&1["line"] == 2 and &1["kind"] in ["branch", "condition"])
        )

      refute compile_time_unsupported == []

      report =
        assert_same(
          source,
          "test/fixtures/ctx_module_level.ex",
          HeringCtxFixtures.ModuleLevel,
          fn mod ->
            {mod.run(true), mod.quoted()}
          end
        )

      assert Enum.all?(report["sites"], &(not (&1["kind"] == "branch" and &1["line"] == 2)))
    end

    test "remote and imported macros inspecting AST receive untouched arguments" do
      remote = """
      defmodule HeringCtxFixtures.RemoteMacroTarget do
        require HeringCtxFixtures.InspectingDsl

        def run(flag) do
          HeringCtxFixtures.InspectingDsl.raw(if flag, do: :yes, else: :no)
        end
      end
      """

      assert_same(
        remote,
        "test/fixtures/ctx_remote_macro.ex",
        HeringCtxFixtures.RemoteMacroTarget,
        fn mod ->
          mod.run(true)
        end
      )

      remote_report =
        instrumented(remote, "test/fixtures/ctx_remote_macro.ex", fn mod -> mod.run(true) end)
        |> elem(1)

      macro_call_line = 5

      assert Enum.filter(
               remote_report["sites"],
               &(&1["kind"] in ["branch", "condition"] and &1["line"] == macro_call_line)
             ) == []

      assert Enum.any?(
               remote_report["unsupported"],
               &(&1["kind"] == "branch" and &1["line"] == macro_call_line)
             )

      imported = """
      defmodule HeringCtxFixtures.ImportedMacroTarget do
        import HeringCtxFixtures.InspectingDsl

        def run(flag) do
          raw(if flag, do: :yes, else: :no)
        end
      end
      """

      assert_same(
        imported,
        "test/fixtures/ctx_imported_macro.ex",
        HeringCtxFixtures.ImportedMacroTarget,
        fn mod ->
          mod.run(true)
        end
      )

      imported_report =
        instrumented(imported, "test/fixtures/ctx_imported_macro.ex", fn mod -> mod.run(true) end)
        |> elem(1)

      assert Enum.filter(
               imported_report["sites"],
               &(&1["kind"] in ["branch", "condition"] and &1["line"] == 5)
             ) == []

      assert Enum.any?(
               imported_report["unsupported"],
               &(&1["kind"] == "branch" and &1["line"] == 5)
             )
    end

    test "same-name function and macro in separate modules are distinguished" do
      source = """
      defmodule HeringCtxFixtures.SameNameTarget do
        require HeringCtxFixtures.MacroSame

        def run(flag) do
          a = HeringCtxFixtures.FuncSame.same(if flag, do: :yes, else: :no)
          b = HeringCtxFixtures.MacroSame.same(if flag, do: :no, else: :yes)
          {a, b}
        end
      end
      """

      report =
        assert_same(
          source,
          "test/fixtures/ctx_same_name.ex",
          HeringCtxFixtures.SameNameTarget,
          fn mod ->
            mod.run(true)
          end
        )

      branch_lines =
        report["sites"]
        |> Enum.filter(&(&1["kind"] == "branch" and &1["outcome"] == "then"))
        |> Enum.map(& &1["line"])
        |> Enum.uniq()

      assert branch_lines == [5]
      assert Enum.any?(report["unsupported"], &(&1["kind"] == "branch" and &1["line"] == 6))

      assert {:error, {:unsupported, entries}} =
               Session.start_source(
                 source,
                 "test/fixtures/ctx_same_name_strict.ex",
                 strict: true
               )

      assert Enum.any?(entries, &(&1["kind"] == "branch" and &1["line"] == 6))
    end
  end
end
