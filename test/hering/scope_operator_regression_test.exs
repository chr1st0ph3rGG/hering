defmodule HeringWP27Fixtures.CustomIf do
  defmacro unquote(:if)(condition, clauses) do
    quote do: {:custom_if, unquote(condition), unquote(Macro.escape(clauses))}
  end
end

defmodule HeringWP27Fixtures.CustomOps do
  defmacro unquote(:and)(left, right) do
    quote do: {:custom_and, unquote(left), unquote(right)}
  end

  defmacro unquote(:or)(left, right) do
    quote do: {:custom_or, unquote(left), unquote(right)}
  end

  defmacro unquote(:&&)(left, right) do
    quote do: {:custom_andand, unquote(left), unquote(right)}
  end

  defmacro unquote(:||)(left, right) do
    quote do: {:custom_oror, unquote(left), unquote(right)}
  end

  defmacro unquote(:if)(condition, clauses) do
    quote do: {:custom_if, unquote(condition), unquote(Macro.escape(clauses))}
  end

  defmacro unquote(:unless)(condition, clauses) do
    quote do: {:custom_unless, unquote(condition), unquote(Macro.escape(clauses))}
  end
end

defmodule HeringWP27Fixtures.FunctionConditionals do
  def unquote(:if)(condition, clauses), do: {:function_if, condition, clauses}
  def unquote(:unless)(condition, clauses), do: {:function_unless, condition, clauses}
end

defmodule HeringWP27Fixtures.ScopeMacro do
  defmacro pick(ast) do
    shape =
      case ast do
        {:&&, _, _} -> :raw_andand
        {:and, _, _} -> :raw_and
        {:||, _, _} -> :raw_oror
        {:or, _, _} -> :raw_or
        _ -> :rewritten
      end

    quote do: unquote(shape)
  end
end

defmodule HeringWP27Fixtures.ScopeFunction do
  def pick(value), do: {:function_pick, value}
end

defmodule HeringWP27Fixtures.OtherKernelMacro do
  defmacro unquote(:if)(condition, clauses) do
    quote do: {:other_kernel_if, unquote(condition), unquote(Macro.escape(clauses))}
  end

  defmacro unquote(:unless)(condition, clauses) do
    quote do: {:other_kernel_unless, unquote(condition), unquote(Macro.escape(clauses))}
  end
end

defmodule HeringWP27Fixtures.PrivateDefaultMacro do
  defmacro shape(ast, suffix \\ :ok) do
    shape =
      case ast do
        {:&&, _, _} -> :raw_andand
        {:and, _, _} -> :raw_and
        _ -> :other
      end

    quote do: {unquote(shape), unquote(suffix)}
  end
end

defmodule HeringWP27Fixtures.DefaultFunction do
  def compute(value, factor \\ 2), do: {value, factor}
end

defmodule HeringWP29Fixtures.MacroIn do
  defmacro unquote(:in)(left, right) do
    quote do: {:user_in, unquote(left), unquote(right)}
  end
end

defmodule HeringWP29Fixtures.UsingInjector do
  defmacro __using__(_opts) do
    Process.put(:hering_wp29_use_count, Process.get(:hering_wp29_use_count, 0) + 1)

    quote do
      import Kernel, except: [if: 2]
      import HeringWP27Fixtures.CustomIf, only: [if: 2]

      defmacro injected_shape(ast) do
        case ast do
          {:&&, _, _} -> :raw_andand
          {:and, _, _} -> :raw_and
          _ -> :rewritten
        end
      end
    end
  end
end

defmodule HeringWP29Fixtures.ScopeInjectionMacro do
  defmacro inject_scope do
    quote do
      import Kernel, except: [if: 2]
      import HeringWP27Fixtures.CustomIf, only: [if: 2]
    end
  end

  defmacro inject_scope(_value) do
    quote do
      import Kernel, except: [if: 2]
      import HeringWP27Fixtures.CustomIf, only: [if: 2]
    end
  end
end

defmodule HeringWP29Fixtures.PipeArgMarker do
  def mark(value) do
    Process.put(:hering_wp37_arg_evals, Process.get(:hering_wp37_arg_evals, 0) + 1)
    value
  end
end

defmodule HeringIssue51Fixtures.BooleanOps do
  defmacro unquote(:and)(lhs, rhs) do
    quote do: unquote(lhs) === true && unquote(rhs) === true
  end
end

defmodule HeringWP27.ScopeOperatorRegressionTest do
  use ExUnit.Case, async: false

  alias Hering.{Instrumenter, Session}

  defp capture(fun) do
    {:ok, fun.()}
  rescue
    exception -> {:error, exception.__struct__, Exception.message(exception)}
  end

  defp purge(module) do
    _ = :code.purge(module)
    _ = :code.delete(module)
    _ = :code.purge(module)
    :ok
  end

  defp baseline(source, module, fun) do
    purge(module)

    try do
      [{^module, _}] = Code.compile_string(source, "wp27_baseline.ex")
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

  defp lines_of(source, snippet) do
    source
    |> String.split("\n")
    |> Enum.with_index(1)
    |> Enum.filter(fn {line, _index} -> String.contains?(line, snippet) end)
    |> Enum.map(&elem(&1, 1))
  end

  defp line_of(source, snippet) do
    case lines_of(source, snippet) do
      [line] -> line
      other -> raise "expected one line for #{inspect(snippet)}, got #{inspect(other)}"
    end
  end

  defp line_hits(report, kind, line, outcome) do
    report["sites"]
    |> Enum.filter(&(&1["kind"] == kind and &1["line"] == line and &1["outcome"] == outcome))
    |> Enum.map(& &1["hits"])
    |> Enum.sum()
  end

  defp sites_on_line(report, kind, line) do
    report["sites"]
    |> Enum.filter(&(&1["kind"] == kind and &1["line"] == line))
  end

  defp unsupported_lines(report, kind, reason_substring) do
    report["unsupported"]
    |> Enum.filter(&(&1["kind"] == kind and String.contains?(&1["reason"], reason_substring)))
    |> Enum.map(& &1["line"])
    |> Enum.sort()
  end

  defp completeness(report), do: report["completeness"]

  defp column_of(source, line_number, snippet) do
    line = source |> String.split("\n") |> Enum.at(line_number - 1)

    case :binary.match(line, snippet) do
      {index, _length} ->
        index + 1

      :nomatch ->
        raise "expected #{inspect(snippet)} on line #{line_number}: #{inspect(line)}"
    end
  end

  defp outcomes_on_line(report, kind, line) do
    report["sites"]
    |> Enum.filter(&(&1["kind"] == kind and &1["line"] == line))
    |> Map.new(&{{&1["column"], &1["outcome"]}, &1["hits"]})
  end

  defp condition_zeroes(columns) do
    Enum.reduce(columns, %{}, fn column, acc ->
      acc
      |> Map.put({column, "true"}, 0)
      |> Map.put({column, "false"}, 0)
    end)
  end

  defp unsupported_conditions(report) do
    report["unsupported"]
    |> Enum.filter(&(&1["kind"] == "condition" and &1["reason"] =~ "tail-position"))
    |> Enum.map(&{&1["line"], &1["column"]})
    |> Enum.sort()
  end

  describe "branch-local lexical scope" do
    test "import inside an if arm does not leak to sibling or later Kernel.if" do
      source = """
      defmodule HeringWP27.ScopeImport do
        def run(flag) do
          if flag do
            import Kernel, except: [if: 2]
            import HeringWP27Fixtures.CustomIf, only: [if: 2]
            if(false, do: :then_value, else: :then_else)
          else
            if(true, do: :else_yes, else: :else_no)
          end
        end

        def nested do
          if true do
            if true do
              import Kernel, except: [if: 2]
              import HeringWP27Fixtures.CustomIf, only: [if: 2]
              if(false, do: :inner_value, else: :inner_else)
            else
              :inner_no
            end

            if(true, do: :after_nested, else: :nested_else)
          else
            :outer_no
          end
        end
      end
      """

      custom_run_line = line_of(source, "if(false, do: :then_value")
      custom_nested_line = line_of(source, "if(false, do: :inner_value")
      else_kernel_line = line_of(source, "if(true, do: :else_yes")
      after_kernel_line = line_of(source, "if(true, do: :after_nested")

      report_false =
        assert_same(
          source,
          "test/fixtures/wp27_scope_import.ex",
          HeringWP27.ScopeImport,
          fn mod -> mod.run(false) end
        )

      assert unsupported_lines(report_false, "branch", "macro expansion") ==
               Enum.sort([custom_run_line, custom_nested_line])

      refute else_kernel_line in unsupported_lines(report_false, "branch", "")
      refute after_kernel_line in unsupported_lines(report_false, "branch", "")

      assert Enum.sort(
               Enum.map(sites_on_line(report_false, "branch", else_kernel_line), & &1["outcome"])
             ) ==
               ["else", "then"]

      assert line_hits(report_false, "branch", else_kernel_line, "then") == 1
      assert line_hits(report_false, "branch", else_kernel_line, "else") == 0
      assert line_hits(report_false, "condition", else_kernel_line, "true") == 1
      assert line_hits(report_false, "condition", else_kernel_line, "false") == 0

      assert Enum.sort(
               Enum.map(sites_on_line(report_false, "branch", after_kernel_line), & &1["outcome"])
             ) ==
               ["else", "then"]

      assert completeness(report_false)["branch"] == "incomplete"
      assert completeness(report_false)["condition"] == "unknown"
      assert completeness(report_false)["statement"] == "complete"
      assert completeness(report_false)["function"] == "complete"

      report_nested =
        assert_same(
          source,
          "test/fixtures/wp27_scope_import.ex",
          HeringWP27.ScopeImport,
          fn mod -> mod.nested() end
        )

      assert line_hits(report_nested, "branch", after_kernel_line, "then") == 1
      assert line_hits(report_nested, "branch", after_kernel_line, "else") == 0
      assert line_hits(report_nested, "condition", after_kernel_line, "true") == 1

      assert unsupported_lines(report_nested, "branch", "macro expansion") ==
               Enum.sort([custom_run_line, custom_nested_line])

      assert {:error, {:unsupported, entries}} =
               Session.start_source(source, "test/fixtures/wp27_scope_import.ex", strict: true)

      assert Enum.sort(Enum.map(entries, & &1["line"])) ==
               Enum.sort([custom_run_line, custom_nested_line])
    end

    test "alias inside an if arm does not leak to sibling or subsequent remote macro calls" do
      source = """
      defmodule HeringWP27.ScopeAlias do
        require HeringWP27Fixtures.ScopeMacro, as: Target

        def run(flag) do
          result =
            if flag do
              alias HeringWP27Fixtures.ScopeFunction, as: Target
              Target.pick(:then_value)
            else
              Target.pick(1 && 2)
            end

          after_value = Target.pick(1 && 2)
          {result, after_value}
        end
      end
      """

      if_line = line_of(source, "if flag do")
      [else_macro_line, after_macro_line] = lines_of(source, "Target.pick(1 && 2)")

      report_true =
        assert_same(
          source,
          "test/fixtures/wp27_scope_alias.ex",
          HeringWP27.ScopeAlias,
          fn mod -> mod.run(true) end
        )

      assert unsupported_lines(report_true, "branch", "macro expansion") ==
               Enum.sort([else_macro_line, after_macro_line])

      assert report_true["sites"]
             |> Enum.filter(&(&1["kind"] in ["branch", "condition"]))
             |> Enum.map(& &1["line"])
             |> Enum.uniq() == [if_line]

      assert line_hits(report_true, "branch", if_line, "then") == 1
      assert line_hits(report_true, "branch", if_line, "else") == 0
      assert line_hits(report_true, "condition", if_line, "true") == 1

      report_false =
        assert_same(
          source,
          "test/fixtures/wp27_scope_alias.ex",
          HeringWP27.ScopeAlias,
          fn mod -> mod.run(false) end
        )

      assert line_hits(report_false, "branch", if_line, "then") == 0
      assert line_hits(report_false, "branch", if_line, "else") == 1
      assert line_hits(report_false, "condition", if_line, "false") == 1

      assert report_false["sites"]
             |> Enum.filter(&(&1["kind"] in ["branch", "condition"]))
             |> Enum.all?(&(&1["line"] == if_line))

      assert {:error, {:unsupported, entries}} =
               Session.start_source(source, "test/fixtures/wp27_scope_alias.ex", strict: true)

      assert Enum.sort(Enum.map(entries, & &1["line"])) ==
               Enum.sort([else_macro_line, after_macro_line])
    end

    test "clean branch-local import isolates from a later supported Kernel.if and passes strict" do
      source = """
      defmodule HeringWP27.ScopeImportClean do
        def run(flag) do
          if flag do
            import Kernel, except: [if: 2]
            import HeringWP27Fixtures.FunctionConditionals, only: [if: 2]
            _ = is_integer(1)
            if(false, do: :then_value, else: :then_else)
          else
            if(true, do: :else_yes, else: :else_no)
          end
        end
      end
      """

      else_kernel_line = line_of(source, "if(true, do: :else_yes")

      report =
        assert_same(
          source,
          "test/fixtures/wp27_scope_import_clean.ex",
          HeringWP27.ScopeImportClean,
          fn mod -> mod.run(false) end
        )

      assert report["unsupported"] == []

      assert Enum.sort(
               Enum.map(sites_on_line(report, "branch", else_kernel_line), & &1["outcome"])
             ) ==
               ["else", "then"]

      assert line_hits(report, "branch", else_kernel_line, "then") == 1
      assert line_hits(report, "condition", else_kernel_line, "true") == 1

      assert completeness(report) == %{
               "line" => "complete",
               "statement" => "complete",
               "function" => "complete",
               "branch" => "complete",
               "condition" => "complete"
             }

      assert {:ok, _session} =
               Session.start_source(source, "test/fixtures/wp27_scope_import_clean.ex",
                 strict: true
               )
    end

    test "case and cond clause aliases do not leak between clauses" do
      source = """
      defmodule HeringWP27.ScopeClauses do
        require HeringWP27Fixtures.ScopeMacro, as: Target

        def case_run(x) do
          case x do
            1 ->
              alias HeringWP27Fixtures.ScopeFunction, as: Target
              Target.pick(:one)

            _ ->
              Target.pick(1 && 2)
          end
        end

        def cond_run(x) do
          cond do
            x == 1 ->
              alias HeringWP27Fixtures.ScopeFunction, as: Target
              Target.pick(:one)

            true ->
              Target.pick(1 && 2)
          end
        end
      end
      """

      [case_else_line, cond_else_line] = lines_of(source, "Target.pick(1 && 2)")

      for {call, _expected} <- [
            {fn mod -> mod.case_run(1) end, {:function_pick, :one}},
            {fn mod -> mod.case_run(2) end, :raw_andand},
            {fn mod -> mod.cond_run(1) end, {:function_pick, :one}},
            {fn mod -> mod.cond_run(2) end, :raw_andand}
          ] do
        report =
          assert_same(
            source,
            "test/fixtures/wp27_scope_clauses.ex",
            HeringWP27.ScopeClauses,
            call
          )

        assert unsupported_lines(report, "branch", "macro expansion") ==
                 Enum.sort([case_else_line, cond_else_line])

        assert sites_on_line(report, "branch", case_else_line) == []
        assert sites_on_line(report, "condition", case_else_line) == []
        assert sites_on_line(report, "branch", cond_else_line) == []
        assert sites_on_line(report, "condition", cond_else_line) == []
      end
    end
  end

  describe "Boolean operator resolution" do
    test "imported shadowed Boolean operators preserve semantics and fail closed" do
      source = """
      defmodule HeringWP27.ImportedOps do
        import Kernel, except: [and: 2, or: 2, &&: 2, ||: 2, if: 2, unless: 2]
        import HeringWP27Fixtures.CustomOps

        def run_and do
          value = true and false
          {:result, value}
        end

        def run_or do
          value = true or false
          {:result, value}
        end

        def run_andand do
          value = 1 && 2
          {:result, value}
        end

        def run_oror do
          value = false || 3
          {:result, value}
        end

        def run_if do
          value = if(false, do: :a, else: :b)
          {:result, value}
        end

        def run_unless do
          value = unless(false, do: :a, else: :b)
          {:result, value}
        end
      end
      """

      calls = [
        {"true and false", fn mod -> mod.run_and() end},
        {"true or false", fn mod -> mod.run_or() end},
        {"1 && 2", fn mod -> mod.run_andand() end},
        {"false || 3", fn mod -> mod.run_oror() end},
        {"if(false, do: :a, else: :b)", fn mod -> mod.run_if() end},
        {"unless(false, do: :a, else: :b)", fn mod -> mod.run_unless() end}
      ]

      call_lines = for {snippet, _call} <- calls, do: line_of(source, snippet)

      reports =
        for {_snippet, call} <- calls do
          assert_same(source, "test/fixtures/wp27_imported_ops.ex", HeringWP27.ImportedOps, call)
        end

      for report <- reports do
        assert unsupported_lines(report, "branch", "macro expansion") == Enum.sort(call_lines)
        assert Enum.filter(report["sites"], &(&1["kind"] in ["branch", "condition"])) == []
        assert completeness(report)["branch"] == "incomplete"
        assert completeness(report)["condition"] == "unknown"
        assert completeness(report)["statement"] == "complete"
        assert completeness(report)["function"] == "complete"
      end

      assert {:error, {:unsupported, entries}} =
               Session.start_source(source, "test/fixtures/wp27_imported_ops.ex", strict: true)

      assert Enum.sort(Enum.map(entries, & &1["line"])) == Enum.sort(call_lines)
      assert Enum.all?(entries, &(&1["kind"] == "branch"))
    end

    test "local unquote-defined macros are indexed and shadowed operators preserve semantics" do
      source = """
      defmodule HeringWP27.LocalOps do
        import Kernel, except: [and: 2, or: 2, &&: 2, ||: 2, if: 2, unless: 2]

        defmacro unquote(:and)(left, right) do
          quote do: {:local_and, unquote(left), unquote(right)}
        end

        defmacro unquote(:or)(left, right) do
          quote do: {:local_or, unquote(left), unquote(right)}
        end

        defmacro unquote(:&&)(left, right) do
          quote do: {:local_andand, unquote(left), unquote(right)}
        end

        defmacro unquote(:||)(left, right) do
          quote do: {:local_oror, unquote(left), unquote(right)}
        end

        defmacro unquote(:if)(condition, clauses) do
          quote do: {:local_if, unquote(condition), unquote(Macro.escape(clauses))}
        end

        defmacrop unquote(:unless)(condition, clauses) do
          quote do: {:local_private_unless, unquote(condition), unquote(Macro.escape(clauses))}
        end

        def run_and do
          value = true and false
          {:result, value}
        end

        def run_or do
          value = true or false
          {:result, value}
        end

        def run_andand do
          value = 1 && 2
          {:result, value}
        end

        def run_oror do
          value = false || 3
          {:result, value}
        end

        def run_if do
          value = if(false, do: :a, else: :b)
          {:result, value}
        end

        def run_unless do
          value = unless(false, do: :a, else: :b)
          {:result, value}
        end
      end
      """

      call_snippets = [
        {"true and false", fn mod -> mod.run_and() end},
        {"true or false", fn mod -> mod.run_or() end},
        {"1 && 2", fn mod -> mod.run_andand() end},
        {"false || 3", fn mod -> mod.run_oror() end},
        {"if(false, do: :a, else: :b)", fn mod -> mod.run_if() end},
        {"unless(false, do: :a, else: :b)", fn mod -> mod.run_unless() end}
      ]

      definition_lines =
        for snippet <- [
              "defmacro unquote(:and)",
              "defmacro unquote(:or)",
              "defmacro unquote(:&&)",
              "defmacro unquote(:||)",
              "defmacro unquote(:if)",
              "defmacrop unquote(:unless)"
            ],
            do: line_of(source, snippet)

      call_lines = for {snippet, _} <- call_snippets, do: line_of(source, snippet)
      expected_unsupported = Enum.sort(definition_lines ++ call_lines)

      reports =
        for {_snippet, call} <- call_snippets do
          assert_same(source, "test/fixtures/wp27_local_ops.ex", HeringWP27.LocalOps, call)
        end

      for report <- reports do
        assert unsupported_lines(report, "branch", "macro definitions") ==
                 Enum.sort(definition_lines)

        assert unsupported_lines(report, "branch", "macro expansion") == Enum.sort(call_lines)
        assert Enum.filter(report["sites"], &(&1["kind"] in ["branch", "condition"])) == []
        assert completeness(report)["branch"] == "incomplete"
        assert completeness(report)["condition"] == "unknown"
      end

      assert {:error, {:unsupported, entries}} =
               Session.start_source(source, "test/fixtures/wp27_local_ops.ex", strict: true)

      assert Enum.sort(Enum.map(entries, & &1["line"])) == expected_unsupported
    end

    test "qualified Kernel Boolean operators remain supported decisions" do
      source = """
      defmodule HeringWP27.QualifiedOps do
        def run_and do
          value = Kernel.and(true, false)
          {:result, value}
        end

        def run_or do
          value = Kernel.or(false, true)
          {:result, value}
        end

        def run_andand do
          value = Kernel.&&(0, :yes)
          {:result, value}
        end

        def run_oror do
          value = Kernel.||(0, :yes)
          {:result, value}
        end
      end
      """

      line_by_fun = %{
        "run_and" => line_of(source, "Kernel.and(true, false)"),
        "run_or" => line_of(source, "Kernel.or(false, true)"),
        "run_andand" => line_of(source, "Kernel.&&(0, :yes)"),
        "run_oror" => line_of(source, "Kernel.||(0, :yes)")
      }

      for {fun, line} <- line_by_fun do
        report =
          assert_same(
            source,
            "test/fixtures/wp27_qualified_ops.ex",
            HeringWP27.QualifiedOps,
            fn mod -> apply(mod, String.to_atom(fun), []) end
          )

        assert report["unsupported"] == []

        assert Enum.sort(Enum.map(sites_on_line(report, "branch", line), & &1["outcome"])) ==
                 ["evaluated", "skipped"]

        assert completeness(report) == %{
                 "line" => "complete",
                 "statement" => "complete",
                 "function" => "complete",
                 "branch" => "complete",
                 "condition" => "complete"
               }
      end

      assert {:ok, _session} =
               Session.start_source(source, "test/fixtures/wp27_qualified_ops.ex", strict: true)
    end
  end

  describe "Boolean condition classification (issue 51)" do
    test "equivalent local and qualified Kernel Boolean conditions have the same inventory and hits" do
      source = """
      defmodule HeringIssue51.BooleanConditions do
        def local_if(lhs, rhs) do
          if lhs and rhs do
            :yes
          else
            :no
          end
        end

        def qualified_if(lhs, rhs) do
          if Kernel.and(lhs, rhs) do
            :yes
          else
            :no
          end
        end
      end
      """

      local_line = line_of(source, "if lhs and rhs do")
      qualified_line = line_of(source, "if Kernel.and(lhs, rhs) do")

      cases = [
        {
          "local_if",
          local_line,
          column_of(source, local_line, "lhs"),
          column_of(source, local_line, "rhs")
        },
        {
          "qualified_if",
          qualified_line,
          column_of(source, qualified_line, "lhs"),
          column_of(source, qualified_line, "rhs")
        }
      ]

      assert {:ok, inventory} =
               Instrumenter.inventory(source, "test/fixtures/issue51_boolean_conditions.ex")

      for {_fun, line, lhs_col, rhs_col} <- cases do
        assert outcomes_on_line(inventory, "condition", line) ==
                 condition_zeroes([lhs_col, rhs_col])
      end

      for {fun, line, lhs_col, rhs_col} <- cases do
        report =
          assert_same(
            source,
            "test/fixtures/issue51_boolean_conditions.ex",
            HeringIssue51.BooleanConditions,
            fn mod ->
              {
                apply(mod, String.to_atom(fun), [true, false]),
                apply(mod, String.to_atom(fun), [false, true]),
                apply(mod, String.to_atom(fun), [true, true])
              }
            end
          )

        assert outcomes_on_line(report, "condition", line) == %{
                 {lhs_col, "true"} => 2,
                 {lhs_col, "false"} => 1,
                 {rhs_col, "true"} => 1,
                 {rhs_col, "false"} => 1
               }

        assert line_hits(report, "branch", line, "evaluated") == 2
        assert line_hits(report, "branch", line, "skipped") == 1
      end
    end

    test "nested local and qualified Kernel Boolean operands share exact condition sites and short circuit" do
      source = """
      defmodule HeringIssue51.NestedBooleanConditions do
        def local_nested(lhs, rhs, third) do
          _ = lhs and (rhs or third)
          :ok
        end

        def qualified_nested(lhs, rhs, third) do
          _ = lhs and Kernel.or(rhs, third)
          :ok
        end

        def local_truthy(lhs, rhs, third) do
          _ = lhs && Kernel.||(rhs, third)
          :ok
        end

        def qualified_truthy(lhs, rhs, third) do
          _ = lhs && (rhs || third)
          :ok
        end

        def lazy_qualified(lhs) do
          _ = lhs and Kernel.or(mark_rhs(), true)
          :ok
        end

        defp mark_rhs do
          Process.put(:hering_issue51_rhs, true)
          false
        end
      end
      """

      cases = [
        {"local_nested", line_of(source, "_ = lhs and (rhs or third)")},
        {"qualified_nested", line_of(source, "_ = lhs and Kernel.or(rhs, third)")},
        {"local_truthy", line_of(source, "_ = lhs && Kernel.||(rhs, third)")},
        {"qualified_truthy", line_of(source, "_ = lhs && (rhs || third)")}
      ]

      assert {:ok, inventory} =
               Instrumenter.inventory(source, "test/fixtures/issue51_nested_conditions.ex")

      for {_fun, line} <- cases do
        cols = [
          column_of(source, line, "lhs"),
          column_of(source, line, "rhs"),
          column_of(source, line, "third")
        ]

        assert outcomes_on_line(inventory, "condition", line) == condition_zeroes(cols)
      end

      for {fun, line} <- cases do
        lhs_col = column_of(source, line, "lhs")
        rhs_col = column_of(source, line, "rhs")
        third_col = column_of(source, line, "third")

        report =
          assert_same(
            source,
            "test/fixtures/issue51_nested_conditions.ex",
            HeringIssue51.NestedBooleanConditions,
            fn mod ->
              {apply(mod, String.to_atom(fun), [true, false, true]), :done}
            end
          )

        assert outcomes_on_line(report, "condition", line) == %{
                 {lhs_col, "true"} => 1,
                 {lhs_col, "false"} => 0,
                 {rhs_col, "true"} => 0,
                 {rhs_col, "false"} => 1,
                 {third_col, "true"} => 1,
                 {third_col, "false"} => 0
               }
      end

      lazy_line = line_of(source, "_ = lhs and Kernel.or(mark_rhs(), true)")
      lhs_col = column_of(source, lazy_line, "lhs")
      rhs_call_col = column_of(source, lazy_line, "mark_rhs()")
      true_col = column_of(source, lazy_line, "true")

      Process.delete(:hering_issue51_rhs)

      lazy_report =
        assert_same(
          source,
          "test/fixtures/issue51_nested_conditions.ex",
          HeringIssue51.NestedBooleanConditions,
          fn mod -> mod.lazy_qualified(false) end
        )

      assert Process.get(:hering_issue51_rhs) == nil

      assert outcomes_on_line(lazy_report, "condition", lazy_line) == %{
               {lhs_col, "true"} => 0,
               {lhs_col, "false"} => 1,
               {rhs_call_col, "true"} => 0,
               {rhs_call_col, "false"} => 0,
               {true_col, "true"} => 0,
               {true_col, "false"} => 0
             }
    end

    test "tail-position nested Boolean operand unsupported evidence matches local and qualified Kernel operators" do
      source = """
      defmodule HeringIssue51.TailBooleanOperands do
        def local_tail(lhs, rhs, third) do
          lhs and (rhs and third)
        end

        def qualified_tail(lhs, rhs, third) do
          lhs and Kernel.and(rhs, third)
        end
      end
      """

      local_line = line_of(source, "lhs and (rhs and third)")
      qualified_line = line_of(source, "lhs and Kernel.and(rhs, third)")

      expected_unsupported =
        [
          {local_line, column_of(source, local_line, "third")},
          {qualified_line, column_of(source, qualified_line, "third")}
        ]

      assert {:ok, inventory} =
               Instrumenter.inventory(source, "test/fixtures/issue51_tail_conditions.ex")

      assert Enum.sort(unsupported_conditions(inventory)) == Enum.sort(expected_unsupported)

      for {fun, line} <- [{"local_tail", local_line}, {"qualified_tail", qualified_line}] do
        lhs_col = column_of(source, line, "lhs")
        rhs_col = column_of(source, line, "rhs")

        report =
          assert_same(
            source,
            "test/fixtures/issue51_tail_conditions.ex",
            HeringIssue51.TailBooleanOperands,
            fn mod ->
              {
                apply(mod, String.to_atom(fun), [true, true, false]),
                apply(mod, String.to_atom(fun), [false, true, true])
              }
            end
          )

        assert unsupported_conditions(report) == Enum.sort(expected_unsupported)

        assert outcomes_on_line(report, "condition", line) == %{
                 {lhs_col, "true"} => 1,
                 {lhs_col, "false"} => 1,
                 {rhs_col, "true"} => 1,
                 {rhs_col, "false"} => 0
               }

        assert report["completeness"]["condition"] == "incomplete"

        assert {:error, {:unsupported, entries}} =
                 Session.start_source(
                   source,
                   "test/fixtures/issue51_tail_conditions.ex",
                   strict: true
                 )

        assert Enum.all?(
                 entries,
                 &(&1["kind"] == "condition" and &1["reason"] =~ "tail-position")
               )
      end
    end

    test "shadowed local function Boolean operator is classified as an ordinary call in if conditions" do
      source = """
      defmodule HeringIssue51.ShadowedFunctionCondition do
        import Kernel, except: [and: 2]

        def unquote(:and)(lhs, rhs) do
          case {lhs, rhs} do
            {true, true} -> true
            _ -> false
          end
        end

        def run(lhs, rhs) do
          if lhs and rhs do
            :yes
          else
            :no
          end
        end
      end
      """

      condition_line = line_of(source, "if lhs and rhs do")
      lhs_col = column_of(source, condition_line, "lhs")

      assert {:ok, inventory} =
               Instrumenter.inventory(source, "test/fixtures/issue51_shadowed_function.ex")

      assert outcomes_on_line(inventory, "condition", condition_line) ==
               condition_zeroes([lhs_col])

      assert inventory["unsupported"] == []

      report =
        assert_same(
          source,
          "test/fixtures/issue51_shadowed_function.ex",
          HeringIssue51.ShadowedFunctionCondition,
          fn mod -> {mod.run(true, false), mod.run(true, true)} end
        )

      assert outcomes_on_line(report, "condition", condition_line) == %{
               {lhs_col, "true"} => 1,
               {lhs_col, "false"} => 1
             }

      assert line_hits(report, "branch", condition_line, "then") == 1
      assert line_hits(report, "branch", condition_line, "else") == 1
      assert completeness(report)["condition"] == "complete"

      assert {:ok, session} =
               Session.start_source(
                 source,
                 "test/fixtures/issue51_shadowed_function.ex",
                 strict: true
               )

      Session.stop(session)
    end

    test "shadowed imported macro Boolean operator keeps condition sites and fails closed" do
      source = """
      defmodule HeringIssue51.ShadowedMacroCondition do
        import Kernel, except: [and: 2]
        import HeringIssue51Fixtures.BooleanOps, only: [and: 2]

        def run(lhs, rhs) do
          if lhs and rhs do
            :yes
          else
            :no
          end
        end
      end
      """

      condition_line = line_of(source, "if lhs and rhs do")
      lhs_col = column_of(source, condition_line, "lhs")

      assert {:ok, inventory} =
               Instrumenter.inventory(source, "test/fixtures/issue51_shadowed_macro.ex")

      assert outcomes_on_line(inventory, "condition", condition_line) ==
               condition_zeroes([lhs_col])

      assert unsupported_lines(inventory, "branch", "macro expansion") == [condition_line]
      assert completeness(inventory)["condition"] == "unknown"

      report =
        assert_same(
          source,
          "test/fixtures/issue51_shadowed_macro.ex",
          HeringIssue51.ShadowedMacroCondition,
          fn mod -> {mod.run(true, true), mod.run(true, false)} end
        )

      assert outcomes_on_line(report, "condition", condition_line) == %{
               {lhs_col, "true"} => 1,
               {lhs_col, "false"} => 1
             }

      assert unsupported_lines(report, "branch", "macro expansion") == [condition_line]

      assert {:error, {:unsupported, entries}} =
               Session.start_source(
                 source,
                 "test/fixtures/issue51_shadowed_macro.ex",
                 strict: true
               )

      assert Enum.map(entries, & &1["line"]) == [condition_line]
    end

    test "alias-shadowed Kernel remote Boolean macro is not classified as Kernel.and" do
      source = """
      defmodule HeringIssue51.AliasShadowedKernelCondition do
        require HeringIssue51Fixtures.BooleanOps
        alias HeringIssue51Fixtures.BooleanOps, as: Kernel

        def run(lhs, rhs) do
          if Kernel.and(lhs, rhs) do
            :yes
          else
            :no
          end
        end
      end
      """

      condition_line = line_of(source, "if Kernel.and(lhs, rhs) do")

      assert {:ok, inventory} =
               Instrumenter.inventory(
                 source,
                 "test/fixtures/issue51_alias_shadowed_kernel.ex"
               )

      sites = sites_on_line(inventory, "condition", condition_line)
      assert length(sites) == 2
      assert Enum.sort(Enum.map(sites, & &1["outcome"])) == ["false", "true"]

      report =
        assert_same(
          source,
          "test/fixtures/issue51_alias_shadowed_kernel.ex",
          HeringIssue51.AliasShadowedKernelCondition,
          fn mod -> {mod.run(true, true), mod.run(true, false)} end
        )

      hits = sites_on_line(report, "condition", condition_line)

      assert Enum.sort(Enum.map(hits, &{&1["outcome"], &1["hits"]})) == [
               {"false", 1},
               {"true", 1}
             ]

      assert unsupported_lines(report, "branch", "macro expansion") == [condition_line]
      assert completeness(report)["condition"] == "unknown"
    end

    test "tail-position shadowed operator is reported unavailable like an ordinary call" do
      source = """
      defmodule HeringIssue51.TailShadowedOperator do
        import Kernel, except: [and: 2]

        def unquote(:and)(lhs, rhs) do
          case {lhs, rhs} do
            {true, true} -> true
            _ -> false
          end
        end

        def run(lhs, rhs, third) do
          Kernel.and(lhs, rhs and third)
        end
      end
      """

      expression_line = line_of(source, "Kernel.and(lhs, rhs and third)")

      assert {:ok, inventory} =
               Instrumenter.inventory(source, "test/fixtures/issue51_tail_shadowed.ex")

      assert unsupported_conditions(inventory) ==
               [{expression_line, column_of(source, expression_line, "rhs")}]

      assert completeness(inventory)["condition"] == "incomplete"

      report =
        assert_same(
          source,
          "test/fixtures/issue51_tail_shadowed.ex",
          HeringIssue51.TailShadowedOperator,
          fn mod -> mod.run(true, false, true) end
        )

      assert unsupported_conditions(report) ==
               [{expression_line, column_of(source, expression_line, "rhs")}]
    end

    test "opaque lexical context classifies local and qualified Boolean operands identically" do
      source = """
      defmodule HeringIssue51.OpaqueBooleanConditions do
        require HeringWP29Fixtures.ScopeInjectionMacro

        def unqualified(lhs, rhs) do
          HeringWP29Fixtures.ScopeInjectionMacro.inject_scope()
          cond do
            lhs and rhs -> :yes
            true -> :no
          end
        end

        def qualified(lhs, rhs) do
          HeringWP29Fixtures.ScopeInjectionMacro.inject_scope()
          cond do
            Kernel.and(lhs, rhs) -> :yes
            true -> :no
          end
        end
      end
      """

      unqualified_cond_line = line_of(source, "lhs and rhs -> :yes")
      qualified_cond_line = line_of(source, "Kernel.and(lhs, rhs) -> :yes")

      assert {:ok, inventory} =
               Instrumenter.inventory(
                 source,
                 "test/fixtures/issue51_opaque_conditions.ex"
               )

      for line <- [unqualified_cond_line, qualified_cond_line] do
        sites = sites_on_line(inventory, "condition", line)
        assert length(sites) == 2
        assert Enum.sort(Enum.map(sites, & &1["outcome"])) == ["false", "true"]
      end

      assert unsupported_lines(inventory, "condition", "opaque") ==
               [unqualified_cond_line, qualified_cond_line]

      assert completeness(inventory)["condition"] == "unknown"

      report =
        assert_same(
          source,
          "test/fixtures/issue51_opaque_conditions.ex",
          HeringIssue51.OpaqueBooleanConditions,
          fn mod -> {mod.unqualified(true, true), mod.qualified(true, true)} end
        )

      for line <- [unqualified_cond_line, qualified_cond_line] do
        assert Enum.sort(Enum.map(sites_on_line(report, "condition", line), & &1["hits"])) == [
                 0,
                 1
               ]
      end

      assert {:error, {:unsupported, entries}} =
               Session.start_source(
                 source,
                 "test/fixtures/issue51_opaque_conditions.ex",
                 strict: true
               )

      refute entries == []
    end
  end

  describe "positive supported resolution fixtures" do
    test "imported function conditionals remain ordinary calls with parity" do
      source = """
      defmodule HeringWP27.FunctionConditionals do
        import Kernel, except: [if: 2, unless: 2]
        import HeringWP27Fixtures.FunctionConditionals

        def run_if do
          value = if(false, do: :do_value, else: :else_value)
          {:result, value}
        end

        def run_unless do
          value = unless(true, do: :do_value, else: :else_value)
          {:result, value}
        end
      end
      """

      for fun <- ["run_if", "run_unless"] do
        report =
          assert_same(
            source,
            "test/fixtures/wp27_function_conditionals.ex",
            HeringWP27.FunctionConditionals,
            fn mod -> apply(mod, String.to_atom(fun), []) end
          )

        assert report["unsupported"] == []

        assert completeness(report) == %{
                 "line" => "complete",
                 "statement" => "complete",
                 "function" => "complete",
                 "branch" => "complete",
                 "condition" => "complete"
               }
      end

      assert {:ok, _session} =
               Session.start_source(
                 source,
                 "test/fixtures/wp27_function_conditionals.ex",
                 strict: true
               )
    end

    test "local and private AST-inspecting macros keep arguments untouched" do
      source = """
      defmodule HeringWP27.MacroArgs do
        defmacro local_shape(ast) do
          shape =
            case ast do
              {:&&, _, _} -> :raw_andand
              {:and, _, _} -> :raw_and
              _ -> :other
            end

          quote do: unquote(shape)
        end

        defmacrop private_shape(ast) do
          shape =
            case ast do
              {:&&, _, _} -> :raw_andand
              {:and, _, _} -> :raw_and
              _ -> :other
            end

          quote do: unquote(shape)
        end

        def run_local, do: local_shape(1 && 2)
        def run_private, do: private_shape(1 && 2)

        def run_nested do
          local_shape(
            if true do
              :yes
            else
              :no
            end
          )
        end
      end
      """

      definition_lines = [
        line_of(source, "defmacro local_shape"),
        line_of(source, "defmacrop private_shape")
      ]

      local_call_line = line_of(source, "local_shape(1 && 2)")
      nested_call_line = lines_of(source, "local_shape(") |> Enum.max()
      private_call_line = line_of(source, "private_shape(1 && 2)")

      call_lines = [local_call_line, private_call_line, nested_call_line]

      nested_if_line = line_of(source, "if true do")

      for call <- [
            fn mod -> mod.run_local() end,
            fn mod -> mod.run_private() end,
            fn mod -> mod.run_nested() end
          ] do
        report =
          assert_same(source, "test/fixtures/wp27_macro_args.ex", HeringWP27.MacroArgs, call)

        assert unsupported_lines(report, "branch", "macro definitions") ==
                 Enum.sort(definition_lines)

        assert Enum.sort(unsupported_lines(report, "branch", "macro expansion")) ==
                 Enum.sort(call_lines)

        assert sites_on_line(report, "branch", nested_if_line) == []
        assert sites_on_line(report, "condition", nested_if_line) == []
      end
    end

    test "qualified alias-shadowed Kernel macros and default-arity calls preserve positive behavior" do
      source = """
      defmodule HeringWP27.PositiveResolution do
        require HeringWP27Fixtures.OtherKernelMacro
        alias HeringWP27Fixtures.OtherKernelMacro, as: Kernel
        import HeringWP27Fixtures.PrivateDefaultMacro
        import HeringWP27Fixtures.DefaultFunction

        def run_qualified_if, do: Kernel.if(false, do: :a, else: :b)
        def run_qualified_unless, do: Kernel.unless(false, do: :a, else: :b)
        def run_default_macro, do: shape(1 && 2)
        def run_default_macro_full, do: shape(1 && 2, :custom)

        def run_default_function do
          value = compute(1 && 2)
          {:result, value}
        end
      end
      """

      qualified_if_line = line_of(source, "Kernel.if(false")
      qualified_unless_line = line_of(source, "Kernel.unless(false")
      default_macro_line = line_of(source, "def run_default_macro,")
      default_macro_full_line = line_of(source, "def run_default_macro_full,")
      default_function_line = line_of(source, "value = compute(1 && 2)")

      macro_lines = [
        qualified_if_line,
        qualified_unless_line,
        default_macro_line,
        default_macro_full_line
      ]

      report_macro =
        assert_same(
          source,
          "test/fixtures/wp27_positive.ex",
          HeringWP27.PositiveResolution,
          fn mod -> mod.run_default_macro() end
        )

      assert unsupported_lines(report_macro, "branch", "macro expansion") ==
               Enum.sort(macro_lines)

      report_function =
        assert_same(
          source,
          "test/fixtures/wp27_positive.ex",
          HeringWP27.PositiveResolution,
          fn mod -> mod.run_default_function() end
        )

      assert unsupported_lines(report_function, "branch", "macro expansion") ==
               Enum.sort(macro_lines)

      assert Enum.sort(
               Enum.map(
                 sites_on_line(report_function, "branch", default_function_line),
                 & &1["outcome"]
               )
             ) ==
               ["evaluated", "skipped"]

      assert line_hits(report_function, "branch", default_function_line, "evaluated") == 1
      assert line_hits(report_function, "branch", default_function_line, "skipped") == 0
      assert line_hits(report_function, "condition", default_function_line, "true") == 2
    end
  end

  describe "runtime quote unquote expressions" do
    test "decisions inside runtime unquote are instrumented with parity" do
      source = """
      defmodule HeringWP27.Quotes do
        def run_static do
          ast =
            quote do
              if true, do: :quoted_yes, else: :quoted_no
            end

          match?({:if, _, _}, ast)
        end

        def run_dynamic(flag) do
          Process.put(:wp27_quote_side, 0)

          expr =
            quote do
              unquote(
                if flag do
                  Process.put(:wp27_quote_side, Process.get(:wp27_quote_side) + 1)
                  :yes
                else
                  :no
                end
              )
            end

          {value, _binding} = Code.eval_quoted(expr)
          {value, Process.get(:wp27_quote_side)}
        end
      end
      """

      dynamic_if_line = line_of(source, "if flag do")
      static_if_line = line_of(source, "if true, do: :quoted_yes")

      report_true =
        assert_same(
          source,
          "test/fixtures/wp27_quotes.ex",
          HeringWP27.Quotes,
          fn mod -> mod.run_dynamic(true) end
        )

      assert Enum.sort(
               Enum.map(sites_on_line(report_true, "branch", dynamic_if_line), & &1["outcome"])
             ) ==
               ["else", "then"]

      assert line_hits(report_true, "branch", dynamic_if_line, "then") == 1
      assert line_hits(report_true, "branch", dynamic_if_line, "else") == 0
      assert line_hits(report_true, "condition", dynamic_if_line, "true") == 1
      assert line_hits(report_true, "condition", dynamic_if_line, "false") == 0
      assert sites_on_line(report_true, "branch", static_if_line) == []
      assert sites_on_line(report_true, "condition", static_if_line) == []
      assert report_true["unsupported"] == []

      assert completeness(report_true) == %{
               "line" => "complete",
               "statement" => "complete",
               "function" => "complete",
               "branch" => "complete",
               "condition" => "complete"
             }

      report_false =
        assert_same(
          source,
          "test/fixtures/wp27_quotes.ex",
          HeringWP27.Quotes,
          fn mod -> mod.run_dynamic(false) end
        )

      assert line_hits(report_false, "branch", dynamic_if_line, "then") == 0
      assert line_hits(report_false, "branch", dynamic_if_line, "else") == 1
      assert line_hits(report_false, "condition", dynamic_if_line, "false") == 1

      assert_same(source, "test/fixtures/wp27_quotes.ex", HeringWP27.Quotes, fn mod ->
        mod.run_static()
      end)

      assert {:ok, _session} =
               Session.start_source(source, "test/fixtures/wp27_quotes.ex", strict: true)
    end
  end

  describe "WP29 grouped directives and atom import filters" do
    test "grouped alias resolves macro and function targets without speculative rewrite" do
      source = """
      defmodule HeringWP29.GroupedAlias do
        require HeringWP27Fixtures.ScopeMacro
        alias HeringWP27Fixtures.{ScopeMacro, ScopeFunction}

        def macro_run(x), do: ScopeMacro.pick(x && x)
        def function_run(x), do: ScopeFunction.pick(x && x)
      end
      """

      macro_line = line_of(source, "def macro_run")
      function_line = line_of(source, "def function_run")

      report_macro =
        assert_same(
          source,
          "test/fixtures/wp29_grouped_alias.ex",
          HeringWP29.GroupedAlias,
          fn mod -> mod.macro_run(true) end
        )

      assert unsupported_lines(report_macro, "branch", "macro expansion") == [macro_line]
      assert sites_on_line(report_macro, "branch", macro_line) == []
      assert sites_on_line(report_macro, "condition", macro_line) == []
      assert completeness(report_macro)["branch"] == "incomplete"
      assert completeness(report_macro)["condition"] == "unknown"

      report_function =
        assert_same(
          source,
          "test/fixtures/wp29_grouped_alias.ex",
          HeringWP29.GroupedAlias,
          fn mod -> mod.function_run(true) end
        )

      assert unsupported_lines(report_function, "branch", "macro expansion") == [macro_line]
      assert line_hits(report_function, "branch", function_line, "evaluated") == 1
      assert line_hits(report_function, "branch", function_line, "skipped") == 0
      assert line_hits(report_function, "condition", function_line, "true") == 2
      assert line_hits(report_function, "condition", function_line, "false") == 0
    end

    test "grouped import resolves each module and keeps known macro/function evidence" do
      source = """
      defmodule HeringWP29.GroupedImport do
        import HeringWP27Fixtures.{PrivateDefaultMacro, DefaultFunction}

        def macro_run(x), do: shape(x && x)
        def function_run(x), do: compute(x && x)
      end
      """

      macro_line = line_of(source, "def macro_run")
      function_line = line_of(source, "def function_run")

      report_macro =
        assert_same(
          source,
          "test/fixtures/wp29_grouped_import.ex",
          HeringWP29.GroupedImport,
          fn mod -> mod.macro_run(true) end
        )

      assert unsupported_lines(report_macro, "branch", "macro expansion") == [macro_line]
      assert unsupported_lines(report_macro, "branch", "unknown external") == []
      assert sites_on_line(report_macro, "branch", macro_line) == []
      assert sites_on_line(report_macro, "condition", macro_line) == []

      report_function =
        assert_same(
          source,
          "test/fixtures/wp29_grouped_import.ex",
          HeringWP29.GroupedImport,
          fn mod -> mod.function_run(true) end
        )

      assert unsupported_lines(report_function, "branch", "macro expansion") == [macro_line]
      assert unsupported_lines(report_function, "branch", "unknown external") == []
      assert line_hits(report_function, "branch", function_line, "evaluated") == 1
      assert line_hits(report_function, "branch", function_line, "skipped") == 0
      assert line_hits(report_function, "condition", function_line, "true") == 2
    end

    test "grouped require keeps qualified macro calls untouched" do
      source = """
      defmodule HeringWP29.GroupedRequire do
        require HeringWP27Fixtures.{ScopeMacro}

        def run(x), do: HeringWP27Fixtures.ScopeMacro.pick(x && x)
      end
      """

      line = line_of(source, "def run")

      report =
        assert_same(
          source,
          "test/fixtures/wp29_grouped_require.ex",
          HeringWP29.GroupedRequire,
          fn mod -> mod.run(true) end
        )

      assert unsupported_lines(report, "branch", "macro expansion") == [line]
      assert sites_on_line(report, "branch", line) == []
      assert sites_on_line(report, "condition", line) == []
    end

    test "import with only :macros preserves macro arguments and unknown condition evidence" do
      source = """
      defmodule HeringWP29.OnlyMacros do
        import HeringWP27Fixtures.ScopeMacro, only: :macros

        def run(x), do: pick(x && x)
      end
      """

      line = line_of(source, "def run")

      report =
        assert_same(
          source,
          "test/fixtures/wp29_only_macros.ex",
          HeringWP29.OnlyMacros,
          fn mod -> mod.run(true) end
        )

      assert unsupported_lines(report, "branch", "macro expansion") == [line]
      assert sites_on_line(report, "branch", line) == []
      assert sites_on_line(report, "condition", line) == []
      assert completeness(report)["branch"] == "incomplete"
      assert completeness(report)["condition"] == "unknown"
    end

    test "import with only :functions keeps ordinary function calls instrumented" do
      source = """
      defmodule HeringWP29.OnlyFunctions do
        import HeringWP27Fixtures.ScopeFunction, only: :functions

        def run(x), do: pick(x && x)
      end
      """

      line = line_of(source, "def run")

      report =
        assert_same(
          source,
          "test/fixtures/wp29_only_functions.ex",
          HeringWP29.OnlyFunctions,
          fn mod -> mod.run(true) end
        )

      assert report["unsupported"] == []
      assert line_hits(report, "branch", line, "evaluated") == 1
      assert line_hits(report, "branch", line, "skipped") == 0

      assert completeness(report) == %{
               "line" => "complete",
               "statement" => "complete",
               "function" => "complete",
               "branch" => "complete",
               "condition" => "complete"
             }
    end

    test "import Kernel only functions excludes Kernel decision macros explicitly" do
      source = """
      defmodule HeringWP29.KernelOnlyFunctions do
        def run(x) do
          import Kernel, only: :functions
          import HeringWP27Fixtures.FunctionConditionals, only: [if: 2]
          if(x, do: :yes, else: :no)
        end
      end
      """

      line = line_of(source, "if(x, do: :yes")

      report =
        assert_same(
          source,
          "test/fixtures/wp29_kernel_only_functions.ex",
          HeringWP29.KernelOnlyFunctions,
          fn mod -> mod.run(true) end
        )

      assert report["unsupported"] == []
      assert sites_on_line(report, "branch", line) == []
      assert sites_on_line(report, "condition", line) == []

      assert completeness(report) == %{
               "line" => "complete",
               "statement" => "complete",
               "function" => "complete",
               "branch" => "complete",
               "condition" => "complete"
             }
    end

    test "import Kernel only macros keeps Kernel decisions supported" do
      source = """
      defmodule HeringWP29.KernelOnlyMacros do
        import Kernel, only: :macros

        def run_if(x), do: if(x, do: :yes, else: :no)

        def run_andand(x) do
          value = x && :right
          {:result, value}
        end
      end
      """

      if_line = line_of(source, "def run_if")
      andand_line = line_of(source, "value = x && :right")

      report_if =
        assert_same(
          source,
          "test/fixtures/wp29_kernel_only_macros.ex",
          HeringWP29.KernelOnlyMacros,
          fn mod -> mod.run_if(true) end
        )

      assert report_if["unsupported"] == []
      assert line_hits(report_if, "branch", if_line, "then") == 1
      assert line_hits(report_if, "branch", if_line, "else") == 0
      assert line_hits(report_if, "condition", if_line, "true") == 1
      assert line_hits(report_if, "condition", if_line, "false") == 0

      assert completeness(report_if) == %{
               "line" => "complete",
               "statement" => "complete",
               "function" => "complete",
               "branch" => "complete",
               "condition" => "complete"
             }

      report_andand =
        assert_same(
          source,
          "test/fixtures/wp29_kernel_only_macros.ex",
          HeringWP29.KernelOnlyMacros,
          fn mod -> mod.run_andand(true) end
        )

      assert report_andand["unsupported"] == []
      assert line_hits(report_andand, "branch", andand_line, "evaluated") == 1
      assert line_hits(report_andand, "branch", andand_line, "skipped") == 0
      assert line_hits(report_andand, "condition", andand_line, "true") == 2
      assert line_hits(report_andand, "condition", andand_line, "false") == 0
    end

    test "latest Kernel import replaces earlier restrictive import" do
      source = """
      defmodule HeringWP29.RepeatedKernelImports do
        def run(x) do
          import Kernel, only: [if: 2]
          import Kernel, except: [if: 2]
          import HeringWP27Fixtures.FunctionConditionals, only: :functions
          if(x, do: :yes, else: :no)
        end
      end
      """

      line = line_of(source, "if(x, do: :yes")

      report =
        assert_same(
          source,
          "test/fixtures/wp29_repeated_kernel_imports.ex",
          HeringWP29.RepeatedKernelImports,
          fn mod -> mod.run(true) end
        )

      assert report["unsupported"] == []
      assert sites_on_line(report, "branch", line) == []
      assert sites_on_line(report, "condition", line) == []

      assert completeness(report) == %{
               "line" => "complete",
               "statement" => "complete",
               "function" => "complete",
               "branch" => "complete",
               "condition" => "complete"
             }
    end

    test "later import of same module replaces earlier macro import" do
      source = """
      defmodule HeringWP29.RepeatedModuleImports do
        import HeringWP27Fixtures.ScopeMacro, only: [pick: 1]
        import HeringWP27Fixtures.ScopeMacro, except: [pick: 1]
        import HeringWP27Fixtures.ScopeFunction, only: :functions

        def run(x), do: pick(x && x)
      end
      """

      line = line_of(source, "def run")

      report =
        assert_same(
          source,
          "test/fixtures/wp29_repeated_module_imports.ex",
          HeringWP29.RepeatedModuleImports,
          fn mod -> mod.run(true) end
        )

      assert report["unsupported"] == []
      assert line_hits(report, "branch", line, "evaluated") == 1
      assert line_hits(report, "branch", line, "skipped") == 0
      assert line_hits(report, "condition", line, "true") == 2
      assert line_hits(report, "condition", line, "false") == 0
    end

    test "generated guards do not rely on Kernel.in under import exclusion" do
      source = """
      defmodule HeringWP29.ExceptIn do
        import Kernel, except: [in: 2]

        def run_if(x), do: if(x, do: :yes, else: :no)

        def run_andand(x) do
          value = x && :right
          {:result, value}
        end

        def run_oror(x) do
          value = x || :fallback
          {:result, value}
        end

        def run_and(x) do
          value = x and true
          {:result, value}
        end

        def run_or(x) do
          value = x or false
          {:result, value}
        end
      end
      """

      if_line = line_of(source, "def run_if")
      andand_line = line_of(source, "value = x && :right")
      oror_line = line_of(source, "value = x || :fallback")

      report =
        assert_same(
          source,
          "test/fixtures/wp29_except_in.ex",
          HeringWP29.ExceptIn,
          fn mod -> {mod.run_if(false), mod.run_andand(true), mod.run_oror(false)} end
        )

      assert report["unsupported"] == []
      assert line_hits(report, "branch", if_line, "then") == 0
      assert line_hits(report, "branch", if_line, "else") == 1
      assert line_hits(report, "condition", if_line, "false") == 1
      assert line_hits(report, "branch", andand_line, "evaluated") == 1
      assert line_hits(report, "branch", andand_line, "skipped") == 0
      assert line_hits(report, "branch", oror_line, "evaluated") == 1
      assert line_hits(report, "branch", oror_line, "skipped") == 0

      assert completeness(report) == %{
               "line" => "complete",
               "statement" => "complete",
               "function" => "complete",
               "branch" => "complete",
               "condition" => "complete"
             }
    end

    test "generated guards do not resolve through a user macro named in/2" do
      source = """
      defmodule HeringWP29.UserInMacro do
        import Kernel, except: [in: 2]
        import HeringWP29Fixtures.MacroIn

        def run_if(x), do: if(x, do: :yes, else: :no)

        def run_andand(x) do
          value = x && :right
          {:result, value}
        end
      end
      """

      if_line = line_of(source, "def run_if")
      andand_line = line_of(source, "value = x && :right")

      report =
        assert_same(
          source,
          "test/fixtures/wp29_user_in_macro.ex",
          HeringWP29.UserInMacro,
          fn mod -> {mod.run_if(nil), mod.run_andand(false)} end
        )

      assert report["unsupported"] == []
      assert line_hits(report, "branch", if_line, "then") == 0
      assert line_hits(report, "branch", if_line, "else") == 1
      assert line_hits(report, "condition", if_line, "false") == 1
      assert line_hits(report, "branch", andand_line, "evaluated") == 0
      assert line_hits(report, "branch", andand_line, "skipped") == 1
      assert line_hits(report, "condition", andand_line, "false") == 1

      assert completeness(report) == %{
               "line" => "complete",
               "statement" => "complete",
               "function" => "complete",
               "branch" => "complete",
               "condition" => "complete"
             }
    end
  end

  describe "WP29 opaque expansion boundaries" do
    test "use injection is treated as opaque without speculative call rewrite" do
      source = """
      defmodule HeringWP29.UseScope do
        use HeringWP29Fixtures.UsingInjector

        def run_if(x), do: if(x, do: :yes, else: :no)
        def run_injected(x), do: injected_shape(x && x)
      end
      """

      use_line = line_of(source, "use HeringWP29Fixtures.UsingInjector")
      if_line = line_of(source, "def run_if")
      injected_line = line_of(source, "def run_injected")

      Process.delete(:hering_wp29_use_count)
      expected = baseline(source, HeringWP29.UseScope, fn mod -> mod.run_if(true) end)
      assert Process.get(:hering_wp29_use_count, 0) == 1
      Process.delete(:hering_wp29_use_count)

      {actual, report} =
        instrumented(source, "test/fixtures/wp29_use_scope.ex", fn mod -> mod.run_if(true) end)

      assert Process.get(:hering_wp29_use_count, 0) == 1
      assert actual == expected

      assert unsupported_lines(report, "branch", "macro expansion") == [use_line]
      assert unsupported_lines(report, "branch", "opaque") == [if_line, injected_line]
      assert sites_on_line(report, "branch", if_line) == []
      assert sites_on_line(report, "condition", if_line) == []
      assert sites_on_line(report, "branch", injected_line) == []
      assert sites_on_line(report, "condition", injected_line) == []
      assert completeness(report)["branch"] == "unknown"
      assert completeness(report)["condition"] == "unknown"

      report_injected =
        assert_same(
          source,
          "test/fixtures/wp29_use_scope.ex",
          HeringWP29.UseScope,
          fn mod -> mod.run_injected(true) end
        )

      assert unsupported_lines(report_injected, "branch", "opaque") == [if_line, injected_line]

      assert {:error, {:unsupported, entries}} =
               Session.start_source(source, "test/fixtures/wp29_use_scope.ex", strict: true)

      refute entries == []
    end

    test "known macro pipeline preserves opaque scope and raw arguments" do
      source = """
      defmodule HeringWP29.PipeScopeInjection do
        require HeringWP29Fixtures.ScopeInjectionMacro

        def direct(x) do
          HeringWP29Fixtures.ScopeInjectionMacro.inject_scope(HeringWP29Fixtures.PipeArgMarker.mark(x))
          if(x, do: :yes, else: :no)
        end

        def piped(x) do
          HeringWP29Fixtures.PipeArgMarker.mark(x) |> HeringWP29Fixtures.ScopeInjectionMacro.inject_scope()
          if(x, do: :yes, else: :no)
        end
      end
      """

      direct_macro_line = line_of(source, "def direct")

      direct_macro_call_line =
        line_of(source, "inject_scope(HeringWP29Fixtures.PipeArgMarker.mark(x))")

      [direct_if_line, piped_if_line] = lines_of(source, "if(x, do: :yes, else: :no)")

      piped_pipe_line =
        line_of(source, "|> HeringWP29Fixtures.ScopeInjectionMacro.inject_scope()")

      Process.delete(:hering_wp37_arg_evals)

      baseline_run = fn mod ->
        {
          mod.direct(true),
          mod.piped(true),
          mod.direct(false),
          mod.piped(false)
        }
      end

      expected = baseline(source, HeringWP29.PipeScopeInjection, baseline_run)

      assert expected ==
               {:ok,
                {
                  {:custom_if, true, [do: :yes, else: :no]},
                  {:custom_if, true, [do: :yes, else: :no]},
                  {:custom_if, false, [do: :yes, else: :no]},
                  {:custom_if, false, [do: :yes, else: :no]}
                }}

      assert Process.get(:hering_wp37_arg_evals, 0) == 0

      report =
        assert_same(
          source,
          "test/fixtures/wp29_pipe_scope_injection.ex",
          HeringWP29.PipeScopeInjection,
          baseline_run
        )

      assert Process.get(:hering_wp37_arg_evals, 0) == 0

      assert unsupported_lines(report, "branch", "macro expansion") ==
               [direct_macro_call_line, piped_pipe_line]

      assert unsupported_lines(report, "branch", "opaque") == [direct_if_line, piped_if_line]

      for line <- [
            direct_macro_line,
            direct_macro_call_line,
            direct_if_line,
            piped_pipe_line,
            piped_if_line
          ] do
        assert sites_on_line(report, "branch", line) == []
        assert sites_on_line(report, "condition", line) == []
      end

      assert completeness(report)["branch"] == "unknown"
      assert completeness(report)["condition"] == "unknown"

      assert {:error, {:unsupported, entries}} =
               Session.start_source(
                 source,
                 "test/fixtures/wp29_pipe_scope_injection.ex",
                 strict: true
               )

      refute entries == []
    end

    test "known macro pipe preserves raw AST while ordinary function pipe stays supported" do
      macro_source = """
      defmodule HeringWP29.PipeMacroControl do
        require HeringWP27Fixtures.ScopeMacro

        def inspected, do: ((true && :rhs) |> HeringWP27Fixtures.ScopeMacro.pick())
      end
      """

      ordinary_source = """
      defmodule HeringWP29.PipeFunctionControl do
        def ordinary(x) do
          value = (x && :rhs) |> HeringWP27Fixtures.ScopeFunction.pick()
          {:result, value}
        end
      end
      """

      macro_line = line_of(macro_source, "def inspected")
      function_line = line_of(ordinary_source, "value = (x && :rhs)")

      expected_inspected =
        baseline(macro_source, HeringWP29.PipeMacroControl, fn mod -> mod.inspected() end)

      assert expected_inspected == {:ok, :raw_andand}

      report_inspected =
        assert_same(
          macro_source,
          "test/fixtures/wp29_pipe_macro_control.ex",
          HeringWP29.PipeMacroControl,
          fn mod -> mod.inspected() end
        )

      assert sites_on_line(report_inspected, "branch", macro_line) == []
      assert sites_on_line(report_inspected, "condition", macro_line) == []
      assert unsupported_lines(report_inspected, "branch", "macro expansion") == [macro_line]
      assert completeness(report_inspected)["condition"] == "unknown"

      expected_ordinary =
        baseline(ordinary_source, HeringWP29.PipeFunctionControl, fn mod -> mod.ordinary(true) end)

      assert expected_ordinary == {:ok, {:result, {:function_pick, :rhs}}}

      report_ordinary =
        assert_same(
          ordinary_source,
          "test/fixtures/wp29_pipe_function_control.ex",
          HeringWP29.PipeFunctionControl,
          fn mod -> mod.ordinary(true) end
        )

      assert report_ordinary["unsupported"] == []

      assert completeness(report_ordinary) == %{
               "line" => "complete",
               "statement" => "complete",
               "function" => "complete",
               "branch" => "complete",
               "condition" => "complete"
             }

      assert line_hits(report_ordinary, "branch", function_line, "evaluated") == 1
      assert line_hits(report_ordinary, "branch", function_line, "skipped") == 0
      assert line_hits(report_ordinary, "condition", function_line, "true") == 2
      assert line_hits(report_ordinary, "condition", function_line, "false") == 0
    end

    test "opaque macro expansion injecting imports is not speculatively rewritten" do
      source = """
      defmodule HeringWP29.MacroInjectedScope do
        require HeringWP29Fixtures.ScopeInjectionMacro
        HeringWP29Fixtures.ScopeInjectionMacro.inject_scope()

        def run(x), do: if(x, do: :yes, else: :no)
      end
      """

      macro_line = line_of(source, "inject_scope()")
      line = line_of(source, "def run")

      report =
        assert_same(
          source,
          "test/fixtures/wp29_macro_injected_scope.ex",
          HeringWP29.MacroInjectedScope,
          fn mod -> mod.run(true) end
        )

      assert unsupported_lines(report, "branch", "macro expansion") == [macro_line]
      assert unsupported_lines(report, "branch", "opaque") == [line]
      assert sites_on_line(report, "branch", line) == []
      assert sites_on_line(report, "condition", line) == []
      assert completeness(report)["branch"] == "unknown"
      assert completeness(report)["condition"] == "unknown"
    end
  end

  describe "WP30 quote options and unquote semantics" do
    test "quote unquote: false preserves quoted AST and allocates no decision sites" do
      source = """
      defmodule HeringWP30.UnquoteFalse do
        def quoted do
          quote unquote: false do
            unquote(if true, do: :unquote_false_a, else: :unquote_false_b)
          end
        end
      end
      """

      file = "test/fixtures/wp30_unquote_false.ex"
      quoted_line = line_of(source, "unquote(if true, do: :unquote_false_a")

      expected = baseline(source, HeringWP30.UnquoteFalse, fn mod -> mod.quoted() end)
      {actual, report} = instrumented(source, file, fn mod -> mod.quoted() end)

      assert actual == expected
      assert {:ok, {:unquote, _, [{:if, _, _}]}} = actual
      assert sites_on_line(report, "branch", quoted_line) == []
      assert sites_on_line(report, "condition", quoted_line) == []
      assert report["unsupported"] == []

      assert completeness(report) == %{
               "line" => "complete",
               "statement" => "complete",
               "function" => "complete",
               "branch" => "complete",
               "condition" => "complete"
             }

      assert {:ok, _session} = Session.start_source(source, file, strict: true)
    end

    test "quote bind_quoted disables unquote and preserves quoted AST" do
      source = """
      defmodule HeringWP30.BindDisabled do
        def quoted(value) do
          quote bind_quoted: [value: value] do
            unquote(if true, do: :bind_disabled_a, else: :bind_disabled_b)
            value
          end
        end
      end
      """

      file = "test/fixtures/wp30_bind_disabled.ex"
      unquote_line = line_of(source, "unquote(if true, do: :bind_disabled_a")

      expected = baseline(source, HeringWP30.BindDisabled, fn mod -> mod.quoted(:bound) end)
      {actual, report} = instrumented(source, file, fn mod -> mod.quoted(:bound) end)

      assert actual == expected
      assert sites_on_line(report, "branch", unquote_line) == []
      assert sites_on_line(report, "condition", unquote_line) == []
      assert report["unsupported"] == []
      assert completeness(report)["branch"] == "complete"
      assert completeness(report)["condition"] == "complete"
      assert {:ok, _session} = Session.start_source(source, file, strict: true)
    end

    test "quote unquote: true instruments active unquotes with exact hits" do
      source = """
      defmodule HeringWP30.ExplicitTrue do
        def quoted(flag) do
          quote unquote: true do
            unquote(if flag, do: :explicit_a, else: :explicit_b)
          end
        end
      end
      """

      file = "test/fixtures/wp30_explicit_true.ex"
      line = line_of(source, "unquote(if flag, do: :explicit_a")

      report_true =
        assert_same(source, file, HeringWP30.ExplicitTrue, fn mod -> mod.quoted(true) end)

      assert report_true["unsupported"] == []
      assert line_hits(report_true, "branch", line, "then") == 1
      assert line_hits(report_true, "branch", line, "else") == 0
      assert line_hits(report_true, "condition", line, "true") == 1
      assert line_hits(report_true, "condition", line, "false") == 0
      assert completeness(report_true)["branch"] == "complete"
      assert completeness(report_true)["condition"] == "complete"

      report_false =
        assert_same(source, file, HeringWP30.ExplicitTrue, fn mod -> mod.quoted(false) end)

      assert line_hits(report_false, "branch", line, "then") == 0
      assert line_hits(report_false, "branch", line, "else") == 1
      assert line_hits(report_false, "condition", line, "true") == 0
      assert line_hits(report_false, "condition", line, "false") == 1
      assert {:ok, _session} = Session.start_source(source, file, strict: true)
    end

    test "executable bind_quoted values run once in order and instrument decisions" do
      source = """
      defmodule HeringWP30.BindEffects do
        def quoted(flag) do
          Process.put(:wp30_binding_log, [])

          ast =
            quote bind_quoted: [
              first: (
                Process.put(:wp30_binding_log, Process.get(:wp30_binding_log) ++ [:first])
                if flag, do: :first_yes, else: :first_no
              ),
              second: (
                Process.put(:wp30_binding_log, Process.get(:wp30_binding_log) ++ [:second])
                if flag, do: :second_yes, else: :second_no
              )
            ] do
              {first, second}
            end

          {ast, Process.get(:wp30_binding_log)}
        end
      end
      """

      file = "test/fixtures/wp30_bind_effects.ex"
      first_line = line_of(source, "if flag, do: :first_yes")
      second_line = line_of(source, "if flag, do: :second_yes")

      expected = baseline(source, HeringWP30.BindEffects, fn mod -> mod.quoted(true) end)
      assert {:ok, {_ast, [:first, :second]}} = expected
      {actual, report_true} = instrumented(source, file, fn mod -> mod.quoted(true) end)
      assert actual == expected

      for line <- [first_line, second_line] do
        assert line_hits(report_true, "branch", line, "then") == 1
        assert line_hits(report_true, "branch", line, "else") == 0
        assert line_hits(report_true, "condition", line, "true") == 1
        assert line_hits(report_true, "condition", line, "false") == 0
      end

      assert report_true["unsupported"] == []

      expected_false = baseline(source, HeringWP30.BindEffects, fn mod -> mod.quoted(false) end)
      assert {:ok, {_ast, [:first, :second]}} = expected_false
      {actual_false, report_false} = instrumented(source, file, fn mod -> mod.quoted(false) end)
      assert actual_false == expected_false

      for line <- [first_line, second_line] do
        assert line_hits(report_false, "branch", line, "then") == 0
        assert line_hits(report_false, "branch", line, "else") == 1
        assert line_hits(report_false, "condition", line, "true") == 0
        assert line_hits(report_false, "condition", line, "false") == 1
      end

      assert completeness(report_true)["branch"] == "complete"
      assert completeness(report_true)["condition"] == "complete"
      assert {:ok, _session} = Session.start_source(source, file, strict: true)
    end

    test "active unquote_splicing instruments its expression" do
      source = """
      defmodule HeringWP30.Splicing do
        def quoted(flag) do
          quote do
            [
              unquote_splicing(
                if flag, do: [:left, :right], else: [:fallback]
              )
            ]
          end
        end
      end
      """

      file = "test/fixtures/wp30_splicing.ex"
      line = line_of(source, "if flag, do: [:left, :right]")

      report_true =
        assert_same(source, file, HeringWP30.Splicing, fn mod -> mod.quoted(true) end)

      assert report_true["unsupported"] == []
      assert line_hits(report_true, "branch", line, "then") == 1
      assert line_hits(report_true, "branch", line, "else") == 0
      assert line_hits(report_true, "condition", line, "true") == 1
      assert line_hits(report_true, "condition", line, "false") == 0

      report_false =
        assert_same(source, file, HeringWP30.Splicing, fn mod -> mod.quoted(false) end)

      assert line_hits(report_false, "branch", line, "then") == 0
      assert line_hits(report_false, "branch", line, "else") == 1
      assert line_hits(report_false, "condition", line, "false") == 1
      assert completeness(report_true)["branch"] == "complete"
      assert completeness(report_true)["condition"] == "complete"
      assert {:ok, _session} = Session.start_source(source, file, strict: true)
    end

    test "nested quote levels and escapes preserve AST and effective unquote mode" do
      source = """
      defmodule HeringWP30.NestedQuotes do
        def nested_data do
          quote do
            quote do
              unquote(if true, do: :nested_a, else: :nested_b)
            end
          end
        end

        def escaped(flag) do
          quote do
            unquote(
              quote do
                unquote(if flag, do: :escaped_a, else: :escaped_b)
              end
            )
          end
        end

        def escaped_inner_disabled do
          quote do
            unquote(
              quote unquote: false do
                unquote(if true, do: :disabled_a, else: :disabled_b)
              end
            )
          end
        end

        def outer_disabled do
          quote unquote: false do
            unquote(
              quote do
                unquote(if true, do: :outer_disabled_a, else: :outer_disabled_b)
              end
            )
          end
        end
      end
      """

      file = "test/fixtures/wp30_nested_quotes.ex"
      nested_line = line_of(source, "unquote(if true, do: :nested_a")
      escaped_line = line_of(source, "unquote(if flag, do: :escaped_a")
      inner_disabled_line = line_of(source, "unquote(if true, do: :disabled_a")
      outer_disabled_line = line_of(source, "unquote(if true, do: :outer_disabled_a")

      expected_data = baseline(source, HeringWP30.NestedQuotes, fn mod -> mod.nested_data() end)

      {actual_data, report_data} =
        instrumented(source, file, fn mod -> mod.nested_data() end)

      assert actual_data == expected_data
      assert sites_on_line(report_data, "branch", nested_line) == []
      assert sites_on_line(report_data, "condition", nested_line) == []
      assert report_data["unsupported"] == []
      assert completeness(report_data)["branch"] == "complete"

      expected_escaped =
        baseline(source, HeringWP30.NestedQuotes, fn mod -> mod.escaped(true) end)

      {actual_escaped, report_escaped} =
        instrumented(source, file, fn mod -> mod.escaped(true) end)

      assert actual_escaped == expected_escaped
      assert line_hits(report_escaped, "branch", escaped_line, "then") == 1
      assert line_hits(report_escaped, "branch", escaped_line, "else") == 0
      assert line_hits(report_escaped, "condition", escaped_line, "true") == 1
      assert report_escaped["unsupported"] == []

      expected_inner_disabled =
        baseline(source, HeringWP30.NestedQuotes, fn mod -> mod.escaped_inner_disabled() end)

      {actual_inner_disabled, report_inner_disabled} =
        instrumented(source, file, fn mod -> mod.escaped_inner_disabled() end)

      assert actual_inner_disabled == expected_inner_disabled
      assert sites_on_line(report_inner_disabled, "branch", inner_disabled_line) == []
      assert sites_on_line(report_inner_disabled, "condition", inner_disabled_line) == []
      assert report_inner_disabled["unsupported"] == []

      expected_outer_disabled =
        baseline(source, HeringWP30.NestedQuotes, fn mod -> mod.outer_disabled() end)

      {actual_outer_disabled, report_outer_disabled} =
        instrumented(source, file, fn mod -> mod.outer_disabled() end)

      assert actual_outer_disabled == expected_outer_disabled
      assert sites_on_line(report_outer_disabled, "branch", outer_disabled_line) == []
      assert sites_on_line(report_outer_disabled, "condition", outer_disabled_line) == []
      assert report_outer_disabled["unsupported"] == []
      assert {:ok, _session} = Session.start_source(source, file, strict: true)
    end

    test "unresolvable quote options leave AST untouched and report unknown evidence" do
      source = """
      defmodule HeringWP30.UnknownOptions do
        @quote_options [unquote: false]

        def quoted do
          quote @quote_options do
            unquote(if true, do: :unknown_a, else: :unknown_b)
          end
        end
      end
      """

      file = "test/fixtures/wp30_unknown_options.ex"
      quote_line = line_of(source, "quote @quote_options")
      unquote_line = line_of(source, "unquote(if true, do: :unknown_a")

      expected = baseline(source, HeringWP30.UnknownOptions, fn mod -> mod.quoted() end)
      {actual, report} = instrumented(source, file, fn mod -> mod.quoted() end)

      assert actual == expected
      assert sites_on_line(report, "branch", unquote_line) == []
      assert sites_on_line(report, "condition", unquote_line) == []
      assert unsupported_lines(report, "branch", "quote options") == [quote_line]
      assert unsupported_lines(report, "condition", "quote options") == [quote_line]
      assert completeness(report)["branch"] == "unknown"
      assert completeness(report)["condition"] == "unknown"

      assert {:error, {:unsupported, entries}} =
               Session.start_source(source, file, strict: true)

      refute entries == []
    end

    test "compile-time quote in a module attribute reports unsupported evidence without mutation" do
      source = """
      defmodule HeringWP30.CompileTimeAttributeQuote do
        @quoted (
          quote do
            unquote(if true, do: :attr_compile_a, else: :attr_compile_b)
          end
        )

        def quoted, do: @quoted
      end
      """

      file = "test/fixtures/wp30_compile_time_attribute_quote.ex"
      quote_line = line_of(source, "quote do")
      if_line = line_of(source, "unquote(if true, do: :attr_compile_a")

      expected =
        baseline(source, HeringWP30.CompileTimeAttributeQuote, fn mod -> mod.quoted() end)

      {actual, report} = instrumented(source, file, fn mod -> mod.quoted() end)

      assert actual == expected
      assert sites_on_line(report, "branch", if_line) == []
      assert sites_on_line(report, "condition", if_line) == []
      assert unsupported_lines(report, "branch", "compile-time quote") == [quote_line]
      assert unsupported_lines(report, "condition", "compile-time quote") == [quote_line]
      assert completeness(report)["branch"] == "incomplete"
      assert completeness(report)["condition"] == "incomplete"

      assert {:error, {:unsupported, entries}} =
               Session.start_source(source, file, strict: true)

      refute entries == []
    end

    test "compile-time quote with active unquote reports unsupported evidence" do
      source = """
      defmodule HeringWP30.CompileTimeQuote do
        quote do
          unquote(if true, do: :compile_a, else: :compile_b)
        end

        def run, do: :ok
      end
      """

      file = "test/fixtures/wp30_compile_time_quote.ex"
      quote_line = line_of(source, "quote do")
      if_line = line_of(source, "unquote(if true, do: :compile_a")

      expected = baseline(source, HeringWP30.CompileTimeQuote, fn mod -> mod.run() end)
      {actual, report} = instrumented(source, file, fn mod -> mod.run() end)

      assert actual == expected
      assert sites_on_line(report, "branch", if_line) == []
      assert sites_on_line(report, "condition", if_line) == []
      assert unsupported_lines(report, "branch", "compile-time quote") == [quote_line]
      assert unsupported_lines(report, "condition", "compile-time quote") == [quote_line]
      assert completeness(report)["branch"] == "incomplete"
      assert completeness(report)["condition"] == "incomplete"

      assert {:error, {:unsupported, entries}} =
               Session.start_source(source, file, strict: true)

      refute entries == []
    end
  end
end
