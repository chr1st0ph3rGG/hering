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

  alias Hering.{Instrumenter, Runtime, Session}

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

  defp line_hits(report, kind, line, outcome) do
    report["sites"]
    |> Enum.filter(&(&1["kind"] == kind and &1["line"] == line and &1["outcome"] == outcome))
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
    test "accepts a clean accepted source without unsupported entries" do
      source = """
      defmodule HeringWP20.StrictClean do
        def run(flag), do: if(flag, do: :yes, else: :no)
      end
      """

      assert {:ok, session} =
               Session.start_source(source, "test/fixtures/wp20_strict_clean.ex", strict: true)

      result = apply(session.module, :run, [true])
      assert {:ok, report} = Session.finish(session, result)
      assert report["unsupported"] == []
      assert report["result"] === :yes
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

        def strict(value), do: _ = value and true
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

    test "qualified module-level Kernel decisions do not invent runtime sites" do
      source = """
      defmodule HeringCtxFixtures.QualifiedModuleLevel do
        Kernel.if true do
          def selected, do: :compiled_selected
        else
          def selected, do: :compiled_other
        end

        Kernel.and(true, false)

        def compile_boolean, do: :compiled_boolean

        def runtime(flag), do: Kernel.if(flag, do: :runtime_yes, else: :runtime_no)
      end
      """

      file = "test/fixtures/ctx_qualified_module_level.ex"

      assert {:ok, inventory} = Instrumenter.inventory(source, file)

      compile_time_lines = [2, 8]

      assert Enum.filter(
               inventory["sites"],
               &(&1["kind"] in ["branch", "condition"] and &1["line"] in compile_time_lines)
             ) == []

      assert Enum.sort(
               Enum.map(
                 Enum.filter(
                   inventory["unsupported"],
                   &(&1["kind"] in ["branch", "condition"] and &1["line"] in compile_time_lines)
                 ),
                 &{&1["line"], &1["kind"]}
               )
             ) == [{2, "branch"}, {2, "condition"}, {8, "branch"}, {8, "condition"}]

      assert Enum.filter(
               inventory["unsupported"],
               &(&1["line"] in compile_time_lines and &1["kind"] in ["branch", "condition"])
             )
             |> Enum.all?(&(&1["reason"] =~ "compile-time/module-level"))

      assert inventory["completeness"]["branch"] == "incomplete"
      assert inventory["completeness"]["condition"] == "incomplete"

      run = fn mod ->
        {mod.selected(), mod.compile_boolean(), mod.runtime(true)}
      end

      assert {{:ok, {:compiled_selected, :compiled_boolean, :runtime_yes}}, []} =
               baseline(source, HeringCtxFixtures.QualifiedModuleLevel, run)

      report = assert_same(source, file, HeringCtxFixtures.QualifiedModuleLevel, run)

      assert Enum.filter(
               report["sites"],
               &(&1["kind"] in ["branch", "condition"] and &1["line"] in compile_time_lines)
             ) == []

      assert line_hits(report, "branch", 12, "then") == 1
      assert line_hits(report, "branch", 12, "else") == 0
      assert line_hits(report, "condition", 12, "true") == 1
      assert line_hits(report, "condition", 12, "false") == 0

      assert {:error, {:unsupported, entries}} =
               Session.start_source(source, file, strict: true)

      assert Enum.sort(
               Enum.map(
                 Enum.filter(
                   entries,
                   &(&1["kind"] in ["branch", "condition"] and &1["line"] in compile_time_lines)
                 ),
                 &{&1["line"], &1["kind"]}
               )
             ) == [{2, "branch"}, {2, "condition"}, {8, "branch"}, {8, "condition"}]
    end

    test "qualified runtime Kernel decisions keep branch and condition inventory and parity" do
      source = """
      defmodule HeringCtxFixtures.QualifiedRuntime do
        def direct(flag), do: Kernel.if(flag, do: :direct_yes, else: :direct_no)
        def piped(flag), do: flag |> Kernel.if(do: :piped_yes, else: :piped_no)
        def strict_and(a, b), do: _ = Kernel.and(a, b)
        def strict_or(a, b), do: _ = Kernel.or(a, b)
      end
      """

      file = "test/fixtures/ctx_qualified_runtime.ex"
      assert {:ok, inventory} = Instrumenter.inventory(source, file)
      assert inventory["unsupported"] == []
      assert inventory["completeness"]["branch"] == "complete"
      assert inventory["completeness"]["condition"] == "complete"

      branch_sites_by_line =
        inventory["sites"]
        |> Enum.filter(&(&1["kind"] == "branch"))
        |> Enum.group_by(& &1["line"], & &1["id"])

      for line <- [2, 3] do
        assert length(Map.fetch!(branch_sites_by_line, line)) == 2
      end

      run = fn mod ->
        {
          mod.direct(true),
          mod.direct(false),
          mod.piped(true),
          mod.piped(false),
          mod.strict_and(true, false),
          mod.strict_and(false, true),
          mod.strict_or(true, false),
          mod.strict_or(false, true)
        }
      end

      assert {{:ok, {:direct_yes, :direct_no, :piped_yes, :piped_no, false, false, true, true}},
              []} =
               baseline(source, HeringCtxFixtures.QualifiedRuntime, run)

      report = assert_same(source, file, HeringCtxFixtures.QualifiedRuntime, run)

      assert line_hits(report, "branch", 2, "then") == 1
      assert line_hits(report, "branch", 2, "else") == 1
      assert line_hits(report, "condition", 2, "true") == 1
      assert line_hits(report, "condition", 2, "false") == 1
      assert line_hits(report, "branch", 3, "then") == 1
      assert line_hits(report, "branch", 3, "else") == 1
      assert line_hits(report, "condition", 3, "true") == 1
      assert line_hits(report, "condition", 3, "false") == 1
      assert line_hits(report, "branch", 4, "evaluated") == 1
      assert line_hits(report, "branch", 4, "skipped") == 1
      assert line_hits(report, "condition", 4, "true") == 1
      assert line_hits(report, "condition", 4, "false") == 2
      assert line_hits(report, "branch", 5, "evaluated") == 1
      assert line_hits(report, "branch", 5, "skipped") == 1
      assert line_hits(report, "condition", 5, "true") == 2
      assert line_hits(report, "condition", 5, "false") == 1
    end

    test "compile-time quoted attribute and clean runtime unquote keep parity" do
      source = """
      defmodule HeringFidelity.QuoteAttributes do
        @quoted (
          quote unquote: false do
            unquote(if true, do: :attr_a, else: :attr_b)
          end
        )

        def quoted, do: @quoted

        def runtime(flag) do
          quote do
            unquote(if flag, do: :runtime_a, else: :runtime_b)
          end
        end
      end
      """

      file = "test/fixtures/fidelity_quote_attributes.ex"

      report =
        assert_same(source, file, HeringFidelity.QuoteAttributes, fn mod ->
          {mod.quoted(), mod.runtime(true)}
        end)

      assert report["unsupported"] == []

      assert Enum.filter(
               report["sites"],
               &(&1["kind"] in ["branch", "condition"] and &1["line"] == 4)
             ) == []

      assert line_hits(report, "branch", 12, "then") == 1
      assert line_hits(report, "branch", 12, "else") == 0
      assert line_hits(report, "condition", 12, "true") == 1
      assert line_hits(report, "condition", 12, "false") == 0

      report_false =
        assert_same(source, file, HeringFidelity.QuoteAttributes, fn mod ->
          {mod.quoted(), mod.runtime(false)}
        end)

      assert line_hits(report_false, "branch", 12, "then") == 0
      assert line_hits(report_false, "branch", 12, "else") == 1
      assert line_hits(report_false, "condition", 12, "false") == 1
      assert {:ok, _session} = Session.start_source(source, file, strict: true)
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

  describe "runtime finalization" do
    @wp24_source """
    defmodule HeringWP24SessionFixture do
      def run(:stress) do
        tasks =
          for _ <- 1..20 do
            Task.async(fn ->
              for _ <- 1..1000, do: step()
            end)
          end

        Enum.each(tasks, &Task.await(&1, 30_000))
        :stress_done
      end

      def run(:simple), do: :simple_done

      def step do
        :ok
      end
    end
    """

    test "session report path marks evidence incomplete when a known writer stays alive" do
      assert {:ok, session} = Session.start_source(@wp24_source, "test/fixtures/wp24.ex")
      assert apply(session.module, :run, [:simple]) == :simple_done
      parent = self()
      ready = make_ref()
      site = Enum.find(session.sites, &(&1["kind"] == "function"))

      lingering =
        spawn(fn ->
          Runtime.record(session.run.token, site["id"])
          send(parent, {:lingering_ready, self(), ready})

          receive do
            :stop -> :ok
          end
        end)

      assert_receive {:lingering_ready, ^lingering, ^ready}, 5_000

      try do
        assert {:ok, report} = Session.finish(session, :lingering_writer)

        assert report["completeness"] ==
                 %{
                   "line" => "incomplete",
                   "statement" => "incomplete",
                   "function" => "incomplete",
                   "branch" => "incomplete",
                   "condition" => "incomplete"
                 }

        assert Hering.Report.validate!(report) == report
        assert {:error, {:finalization_failed, :closed}} = Session.finish(session, :second)
      after
        send(lingering, :stop)
      end
    end

    test "session report path finalizes once with exact joined counts and derived line counts" do
      assert {:ok, session} = Session.start_source(@wp24_source, "test/fixtures/wp24.ex")
      assert apply(session.module, :run, [:stress]) == :stress_done

      assert {:ok, report} = Session.finish(session, :stress_done)
      assert report["result"] === :stress_done

      function_hits =
        Map.new(
          Enum.filter(report["sites"], &(&1["kind"] == "function")),
          &{&1["line"], &1["hits"]}
        )

      assert function_hits[16] == 20_000

      line17 = Enum.filter(report["sites"], &(&1["kind"] == "line" and &1["line"] == 17))
      assert [%{"hits" => 20_000}] = line17

      statement_line17 =
        Enum.filter(report["sites"], &(&1["kind"] == "statement" and &1["line"] == 17))

      assert Enum.map(statement_line17, & &1["hits"]) == [20_000]

      assert Hering.Report.validate!(report) == report

      assert {:error, {:finalization_failed, :closed}} = Session.finish(session, :second)
      assert :ok = Session.stop(session)
      assert :ok = Session.stop(session)
    end

    test "session finalization fails visibly on invalidation and later runs recover" do
      assert {:ok, session1} = Session.start_source(@wp24_source, "test/fixtures/wp24.ex")
      assert :ok = Runtime.record(session1.run.token, "missing-site")

      assert {:error, {:finalization_failed, {:incomplete, _reason}}} =
               Session.finish(session1, :manual)

      assert {:error, {:finalization_failed, :closed}} = Session.finish(session1, :again)

      assert {:ok, report} = Session.run_fixture("harness/fixtures/decisions.ex", "then")
      assert report["result"] === "yes"
    end

    test "session finalization fails visibly after registry loss in isolated BEAM and later runs recover" do
      ebin = Application.app_dir(:hering, "ebin")

      script = ~S'''
      source = """
      defmodule HeringWP24RegistryFixture do
        def run(_scenario), do: :registry_loss_fixture
      end
      """

      {:ok, session} = Hering.Session.start_source(source, "test/fixtures/wp24_registry.ex")
      registry = Process.whereis(Hering.Runtime.Registry)
      ref = Process.monitor(registry)
      Process.exit(registry, :kill)

      receive do
        {:DOWN, ^ref, :process, ^registry, :killed} -> :ok
      after
        5000 -> raise "registry owner did not terminate"
      end

      {:error, {:finalization_failed, :registry_unavailable}} =
        Hering.Session.finish(session, :manual)

      {:ok, report} = Hering.Session.run_fixture("harness/fixtures/decisions.ex", "then")
      "yes" = report["result"]
      IO.puts("REGISTRY_LOSS_OK")
      '''

      {output, status} =
        System.cmd(System.find_executable("elixir"), ["-pa", ebin, "-e", script],
          stderr_to_stdout: true
        )

      assert status == 0, output
      assert output =~ "REGISTRY_LOSS_OK"
    end
  end

  describe "tail-position semantics" do
    @wp20_bool_source """
    defmodule HeringWP20.TailBoolean do
      def strict_and(n), do: n > 0 and strict_and(n - 1)
      def strict_or(n), do: n <= 0 or strict_or(n - 1)
      def truthy_and(n), do: n > 0 && truthy_and(n - 1)
      def truthy_or(n), do: n <= 0 || truthy_or(n - 1)
    end
    """

    @wp20_nested_source """
    defmodule HeringWP20.TailNested do
      def nested_if(n) do
        if n > 0, do: nested_if(n - 1), else: :if_done
      end
      def nested_case(n) do
        case n do
          0 -> :case_done
          _ -> nested_case(n - 1)
        end
      end
      def nested_cond(n) do
        cond do
          n == 0 -> :cond_done
          true -> nested_cond(n - 1)
        end
      end
      def even?(0), do: true
      def even?(n), do: n > 0 && odd?(n - 1)
      def odd?(0), do: false
      def odd?(n), do: n > 0 && even?(n - 1)
    end
    """

    @wp20_exception_source """
    defmodule HeringWP20.TailExceptions do
      def raise_at(0), do: raise(ArgumentError, "tail boom")
      def raise_at(n), do: n > 0 && raise_at(n - 1)
      def throw_at(0), do: throw(:tail_throw)
      def throw_at(n), do: n > 0 && throw_at(n - 1)
      def exit_at(0), do: exit(:tail_exit)
      def exit_at(n), do: n > 0 && exit_at(n - 1)
    end
    """

    @wp20_probe_source """
    defmodule HeringWP20.TailProbe do
      def loop(n) do
        stack = elem(Process.info(self(), :stack_size), 1)
        heap = elem(Process.info(self(), :total_heap_size), 1)

        if stack > Process.get(:max_stack, 0) do
          Process.put(:max_stack, stack)
        end

        if heap > Process.get(:max_heap, 0) do
          Process.put(:max_heap, heap)
        end

        n > 0 && loop(n - 1)
      end
    end
    """

    defp measure_tail(module, depth) do
      parent = self()
      tag = make_ref()

      pid =
        spawn(fn ->
          Process.put(:max_stack, 0)
          Process.put(:max_heap, 0)
          _ = apply(module, :loop, [depth])
          send(parent, {tag, self(), Process.get(:max_stack), Process.get(:max_heap)})
        end)

      ref = Process.monitor(pid)

      receive do
        {^tag, ^pid, stack, heap} ->
          Process.demonitor(ref, [:flush])
          %{stack: stack, heap: heap}

        {:DOWN, ^ref, :process, ^pid, reason} ->
          flunk("tail probe process crashed at depth #{depth}: #{inspect(reason)}")
      after
        20_000 -> flunk("tail probe timed out at depth #{depth}")
      end
    end

    test "strict and truthy Boolean tail recursion keeps exact supported counts and marks right conditions unavailable" do
      report =
        assert_same(
          @wp20_bool_source,
          "test/fixtures/wp20_tail_boolean.ex",
          HeringWP20.TailBoolean,
          fn mod ->
            {
              mod.strict_and(100_000),
              mod.strict_or(100_000),
              mod.truthy_and(100_000),
              mod.truthy_or(100_000)
            }
          end
        )

      assert function_hits(report) == %{2 => 100_001, 3 => 100_001, 4 => 100_001, 5 => 100_001}

      for line <- 2..5 do
        assert line_statement_hits(report, line) == 100_001
        assert line_hits(report, "branch", line, "evaluated") == 100_000
        assert line_hits(report, "branch", line, "skipped") == 1
      end

      assert line_hits(report, "condition", 2, "true") == 100_000
      assert line_hits(report, "condition", 2, "false") == 1
      assert line_hits(report, "condition", 3, "true") == 1
      assert line_hits(report, "condition", 3, "false") == 100_000
      assert line_hits(report, "condition", 4, "true") == 100_000
      assert line_hits(report, "condition", 4, "false") == 1
      assert line_hits(report, "condition", 5, "true") == 1
      assert line_hits(report, "condition", 5, "false") == 100_000

      tail_conditions = unsupported_where(report, "condition", "tail-position")
      assert tail_conditions == [{2, 36}, {3, 35}, {4, 35}, {5, 35}]
      assert report["completeness"]["condition"] == "incomplete"
      assert report["completeness"]["branch"] == "complete"

      assert {:error, {:unsupported, entries}} =
               Session.start_source(
                 @wp20_bool_source,
                 "test/fixtures/wp20_tail_boolean.ex",
                 strict: true
               )

      assert Enum.all?(entries, &(&1["kind"] == "condition" and &1["reason"] =~ "tail-position"))
    end

    test "nested if/case/cond and mutual recursion remain tail-recursive with exact counts" do
      report =
        assert_same(
          @wp20_nested_source,
          "test/fixtures/wp20_tail_nested.ex",
          HeringWP20.TailNested,
          fn mod ->
            {
              mod.nested_if(100_000),
              mod.nested_case(100_000),
              mod.nested_cond(100_000),
              mod.even?(100_000),
              mod.odd?(100_000)
            }
          end
        )

      assert function_hits(report)[2] == 100_001
      assert function_hits(report)[5] == 100_001
      assert function_hits(report)[11] == 100_001
      assert function_hits(report)[17] == 1
      assert function_hits(report)[18] == 100_000
      assert function_hits(report)[19] == 1
      assert function_hits(report)[20] == 100_000

      selected = fn line -> line_hits(report, "branch", line, "selected") end
      assert selected.(7) == 1
      assert selected.(8) == 100_000
      assert selected.(13) == 1
      assert selected.(14) == 100_000

      assert unsupported_where(report, "condition", "tail-position") == [{18, 30}, {20, 29}]
      assert report["completeness"]["condition"] == "incomplete"
    end

    test "exception outcomes and messages are preserved through tail-position recursion" do
      assert_same(
        @wp20_exception_source,
        "test/fixtures/wp20_tail_exceptions.ex",
        HeringWP20.TailExceptions,
        fn mod -> mod.raise_at(100_000) end
      )

      assert_same(
        @wp20_exception_source,
        "test/fixtures/wp20_tail_exceptions.ex",
        HeringWP20.TailExceptions,
        fn mod -> mod.throw_at(100_000) end
      )

      assert_same(
        @wp20_exception_source,
        "test/fixtures/wp20_tail_exceptions.ex",
        HeringWP20.TailExceptions,
        fn mod -> mod.exit_at(100_000) end
      )
    end

    test "instrumented tail recursion keeps constant stack and bounded heap growth" do
      module = HeringWP20.TailProbe
      baseline_file = "wp20_tail_probe_baseline.ex"

      purge(module)

      baseline =
        try do
          [{^module, _}] = Code.compile_string(@wp20_probe_source, baseline_file)
          {measure_tail(module, 10_000), measure_tail(module, 100_000)}
        after
          purge(module)
        end

      assert {:ok, session} =
               Session.start_source(@wp20_probe_source, "test/fixtures/wp20_tail_probe.ex")

      instrumented =
        try do
          measurements = {measure_tail(module, 10_000), measure_tail(module, 100_000)}
          assert {:ok, report} = Session.finish(session, :probe)
          assert report["completeness"]["condition"] == "incomplete"
          measurements
        after
          Session.stop(session)
        end

      {base_10k, base_100k} = baseline
      {inst_10k, inst_100k} = instrumented

      assert base_100k.stack <= base_10k.stack + 256
      assert inst_100k.stack <= inst_10k.stack + 256
      assert inst_100k.stack <= base_100k.stack + 512
      assert inst_100k.heap <= max(inst_10k.heap * 4, inst_10k.heap + 500_000)
    end
  end
end
