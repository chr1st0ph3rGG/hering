defmodule HeringWP38Fixtures.CustomIfFunction do
  def unquote(:if)(condition, clauses), do: {:wp38_function_if, condition, clauses}
end

defmodule Hering.ProtocolNestedModuleTest do
  use ExUnit.Case, async: false

  alias Hering.{Instrumenter, Runtime}
  alias Hering.Instrumentation.Context

  defp capture(fun) do
    {:ok, fun.()}
  rescue
    exception -> {:error, exception.__struct__, Exception.message(exception)}
  end

  defp purge_modules(modules) do
    Enum.each(modules, fn module ->
      _ = :code.purge(module)
      _ = :code.delete(module)
      _ = :code.purge(module)
    end)
  end

  defp baseline(source, modules, fun) do
    purge_modules(modules)

    try do
      Code.compile_string(source, "wp29_nested_baseline.ex")
      capture(fn -> fun.() end)
    after
      purge_modules(modules)
    end
  end

  defp instrumented(source, file, fun) do
    token = Runtime.new_token()
    {:ok, instrumented} = Instrumenter.instrument(source, file, token)

    ids =
      instrumented.sites
      |> Enum.reject(&(&1["kind"] == "line"))
      |> Enum.map(& &1["id"])

    {:ok, run} = Runtime.start(ids, token: token)

    try do
      instrumented.ast
      |> Instrumenter.to_compilable()
      |> Code.compile_quoted(file)

      result = capture(fn -> fun.() end)
      {:ok, counts, _meta} = Runtime.finalize(run)
      {result, instrumented, counts}
    after
      Runtime.stop(run)
      purge_modules(instrumented.modules)
    end
  end

  defp compiled_modules(source, modules) do
    purge_modules(modules)

    try do
      source
      |> Code.compile_string("wp38_compile_names.ex")
      |> Enum.map(fn {module, _binary} -> module end)
      |> Enum.sort()
    after
      purge_modules(modules)
    end
  end

  defp line_of(source, snippet) do
    case source
         |> String.split("\n")
         |> Enum.with_index(1)
         |> Enum.filter(fn {line, _} -> String.contains?(line, snippet) end) do
      [{_line, number}] -> number
      other -> raise "expected one line for #{inspect(snippet)}, got #{inspect(other)}"
    end
  end

  defp site_hits(sites, counts, kind, line, outcome) do
    sites
    |> Enum.filter(&(&1["kind"] == kind and &1["line"] == line and &1["outcome"] == outcome))
    |> Enum.map(&Map.get(counts, &1["id"], 0))
    |> Enum.sum()
  end

  defp sites_on_line(sites, kind, line) do
    Enum.filter(sites, &(&1["kind"] == kind and &1["line"] == line))
  end

  defp unsupported_lines(instrumented, kind, reason_substring) do
    instrumented.unsupported
    |> Enum.filter(&(&1["kind"] == kind and String.contains?(&1["reason"], reason_substring)))
    |> Enum.map(& &1["line"])
    |> Enum.sort()
  end

  test "nested module names are resolved relative to the enclosing module" do
    source = """
    defmodule HeringTestNested.Outer do
      def run(x), do: __MODULE__.Inner.guard(x)

      defmodule Inner do
        def guard(x), do: if(x > 0, do: :pos, else: :neg)
      end
    end
    """

    assert {:ok, instrumented} = Instrumenter.instrument(source, "lib/outer.ex", "tok")
    assert instrumented.modules == [HeringTestNested.Outer, HeringTestNested.Outer.Inner]
    assert instrumented.module == HeringTestNested.Outer

    compiled =
      Instrumenter.to_compilable(instrumented.ast)
      |> Code.compile_quoted("lib/outer.ex")
      |> Enum.map(fn {module, _binary} -> module end)

    assert HeringTestNested.Outer in compiled
    assert HeringTestNested.Outer.Inner in compiled
  end

  test "nested __MODULE__ module names resolve relative to the enclosing module" do
    source = """
    defmodule HeringModulePath.Outer do
      defmodule __MODULE__.Child do
        def guard(x), do: if(x > 0, do: :pos, else: :neg)
      end

      defmodule __MODULE__.Nested.Grand do
        def value, do: :grand
      end
    end
    """

    modules = [
      HeringModulePath.Outer,
      HeringModulePath.Outer.Child,
      HeringModulePath.Outer.Nested.Grand
    ]

    run = fn ->
      {
        HeringModulePath.Outer.Child.guard(1),
        HeringModulePath.Outer.Child.guard(-1),
        HeringModulePath.Outer.Nested.Grand.value()
      }
    end

    expected = baseline(source, modules, run)

    {actual, instrumented, counts} =
      instrumented(source, "test/fixtures/wp35_module_path.ex", run)

    assert actual == expected
    assert {:ok, {:pos, :neg, :grand}} = actual
    assert instrumented.module == HeringModulePath.Outer
    assert instrumented.modules == modules

    {:ok, ast} = Code.string_to_quoted(source, columns: true)
    assert Enum.sort(Map.keys(Context.initial(ast).modules)) == Enum.sort(modules)

    line = line_of(source, "if(x > 0")
    assert site_hits(instrumented.sites, counts, "branch", line, "then") == 1
    assert site_hits(instrumented.sites, counts, "branch", line, "else") == 1
    assert site_hits(instrumented.sites, counts, "condition", line, "true") == 1
    assert site_hits(instrumented.sites, counts, "condition", line, "false") == 1
    assert instrumented.unsupported == []
  end

  test "defimpl local macro retains raw arguments" do
    source = """
    defprotocol HeringWP38.LocalMacroProtocol do
      def run(value)
    end

    defimpl HeringWP38.LocalMacroProtocol, for: Integer do
      defmacrop raw_shape(ast) do
        case ast do
          {:&&, _, _} -> :raw_andand
          _ -> :rewritten
        end
      end

      def run(value), do: raw_shape(value && :rhs)
    end
    """

    modules = [HeringWP38.LocalMacroProtocol, HeringWP38.LocalMacroProtocol.Integer]

    macro_line = line_of(source, "defmacrop raw_shape")
    run_line = line_of(source, "def run(value), do: raw_shape")

    run = fn ->
      apply(HeringWP38.LocalMacroProtocol.Integer, :run, [true])
    end

    expected = baseline(source, modules, run)
    assert expected == {:ok, :raw_andand}
    assert compiled_modules(source, modules) == Enum.sort(modules)

    {actual, instrumented, _counts} =
      instrumented(source, "test/fixtures/wp38_defimpl_local_macro.ex", run)

    assert actual == expected
    assert actual == {:ok, :raw_andand}
    assert HeringWP38.LocalMacroProtocol.Integer in instrumented.modules
    assert HeringWP38.LocalMacroProtocol.Integer in compiled_modules(source, modules)

    assert macro_line > 0 and run_line > macro_line
    assert sites_on_line(instrumented.sites, "branch", run_line) == []
    assert sites_on_line(instrumented.sites, "condition", run_line) == []

    assert unsupported_lines(instrumented, "branch", "macro definitions") == [macro_line]
    assert unsupported_lines(instrumented, "branch", "macro expansion") == [run_line]
    assert instrumented.completeness["branch"] == "incomplete"
    assert instrumented.completeness["condition"] == "unknown"
  end

  test "defimpl scope is independent of sibling implementations" do
    source = """
    defprotocol HeringWP38.ScopeProtocol do
      def run(value)
    end

    defimpl HeringWP38.ScopeProtocol, for: Integer do
      import Kernel, except: [if: 2]
      import HeringWP38Fixtures.CustomIfFunction, only: [if: 2]

      def run(value), do: if(value, do: :integer_yes, else: :integer_no)
    end

    defimpl HeringWP38.ScopeProtocol, for: Float do
      def run(value), do: if(value > 0, do: :float_pos, else: :float_neg)
    end

    defimpl HeringWP38.ScopeProtocol, for: [Atom, BitString] do
      def run(value), do: {:multi, value}
    end
    """

    expected_modules = [
      HeringWP38.ScopeProtocol,
      HeringWP38.ScopeProtocol.Integer,
      HeringWP38.ScopeProtocol.Float,
      HeringWP38.ScopeProtocol.Atom,
      HeringWP38.ScopeProtocol.BitString
    ]

    compiled_names = compiled_modules(source, expected_modules)
    assert compiled_names == Enum.sort(expected_modules)

    integer_line = line_of(source, "def run(value), do: if(value,")
    float_line = line_of(source, "def run(value), do: if(value > 0")
    multi_line = line_of(source, "def run(value), do: {:multi, value}")

    run = fn ->
      {
        apply(HeringWP38.ScopeProtocol.Integer, :run, [true]),
        apply(HeringWP38.ScopeProtocol.Float, :run, [1.0]),
        apply(HeringWP38.ScopeProtocol.Float, :run, [-1.0]),
        apply(HeringWP38.ScopeProtocol.Atom, :run, [:atom]),
        apply(HeringWP38.ScopeProtocol.BitString, :run, ["bits"])
      }
    end

    expected = baseline(source, expected_modules, run)

    assert expected ==
             {:ok,
              {
                {:wp38_function_if, true, [do: :integer_yes, else: :integer_no]},
                :float_pos,
                :float_neg,
                {:multi, :atom},
                {:multi, "bits"}
              }}

    {actual, instrumented, counts} =
      instrumented(source, "test/fixtures/wp38_defimpl_sibling_scope.ex", run)

    assert actual == expected
    assert Enum.sort(instrumented.modules) == compiled_names
    assert instrumented.unsupported == []

    {:ok, ast} = Code.string_to_quoted(source, columns: true)
    assert Enum.sort(Map.keys(Context.initial(ast).modules)) == compiled_names

    assert sites_on_line(instrumented.sites, "branch", integer_line) == []
    assert sites_on_line(instrumented.sites, "condition", integer_line) == []
    assert sites_on_line(instrumented.sites, "branch", multi_line) == []
    assert sites_on_line(instrumented.sites, "condition", multi_line) == []

    assert site_hits(instrumented.sites, counts, "branch", float_line, "then") == 1
    assert site_hits(instrumented.sites, counts, "branch", float_line, "else") == 1
    assert site_hits(instrumented.sites, counts, "condition", float_line, "true") == 1
    assert site_hits(instrumented.sites, counts, "condition", float_line, "false") == 1

    ids = Enum.map(instrumented.sites, & &1["id"])
    assert length(ids) == length(Enum.uniq(ids))
    assert length(sites_on_line(instrumented.sites, "function", multi_line)) == 1
  end

  test "protocol definitions and implementations are accepted and instrumented" do
    source = """
    defprotocol HeringTestNested.Shape do
      def area(value)
    end

    defimpl HeringTestNested.Shape, for: Integer do
      def area(value), do: if(value > 0, do: value * 2, else: 0)
    end

    defimpl HeringTestNested.Shape, for: [Float, Atom] do
      def area(value), do: value
    end

    defmodule HeringTestNested.QuotedImpl do
      defmacro define(module) do
        quote do
          defimpl HeringTestNested.Shape, for: unquote(module) do
            def area(value), do: value
          end
        end
      end
    end
    """

    assert {:ok, instrumented} = Instrumenter.instrument(source, "lib/shape.ex", "tok")
    assert HeringTestNested.Shape in instrumented.modules
    assert HeringTestNested.Shape.Integer in instrumented.modules
    assert HeringTestNested.Shape.Float in instrumented.modules
    assert HeringTestNested.Shape.Atom in instrumented.modules
    assert HeringTestNested.QuotedImpl in instrumented.modules

    allowed_impls = [
      HeringTestNested.Shape.Integer,
      HeringTestNested.Shape.Float,
      HeringTestNested.Shape.Atom
    ]

    refute Enum.any?(
             instrumented.modules,
             &(Atom.to_string(&1) =~ "Shape." and &1 not in allowed_impls)
           )

    compiled =
      Instrumenter.to_compilable(instrumented.ast)
      |> Code.compile_quoted("lib/shape.ex")
      |> Enum.map(fn {module, _binary} -> module end)

    assert HeringTestNested.Shape in compiled
    assert HeringTestNested.Shape.Integer in compiled
    assert HeringTestNested.Shape.Float in compiled
    assert HeringTestNested.Shape.Atom in compiled
    assert Enum.any?(instrumented.sites, &(&1["kind"] == "function"))
  end

  test "nested module inherits enclosing alias and require; sibling keeps inherited scope" do
    source = """
    defmodule HeringWP29Nested.Outer do
      alias HeringWP27Fixtures.OtherKernelMacro, as: Kernel
      require HeringWP27Fixtures.OtherKernelMacro

      def outer(x), do: Kernel.if(x, do: :outer_yes, else: :outer_no)

      defmodule Inner do
        def inherited(x), do: Kernel.if(x, do: :inner_yes, else: :inner_no)
      end

      def sibling(x), do: Kernel.if(x, do: :sibling_yes, else: :sibling_no)
    end
    """

    modules = [HeringWP29Nested.Outer, HeringWP29Nested.Outer.Inner]
    outer_line = line_of(source, "def outer")
    inner_line = line_of(source, "def inherited")
    sibling_line = line_of(source, "def sibling")

    call = fn ->
      {
        apply(HeringWP29Nested.Outer, :outer, [true]),
        apply(HeringWP29Nested.Outer.Inner, :inherited, [false]),
        apply(HeringWP29Nested.Outer, :sibling, [true])
      }
    end

    expected = baseline(source, modules, call)

    {actual, instrumented, _counts} =
      instrumented(source, "test/fixtures/wp29_nested_alias.ex", call)

    assert actual == expected

    assert unsupported_lines(instrumented, "branch", "macro expansion") ==
             Enum.sort([outer_line, inner_line, sibling_line])

    for line <- [outer_line, inner_line, sibling_line] do
      assert Enum.filter(
               instrumented.sites,
               &(&1["kind"] in ["branch", "condition"] and &1["line"] == line)
             ) == []
    end

    assert instrumented.completeness["branch"] == "incomplete"
    assert instrumented.completeness["condition"] == "unknown"
  end

  test "nested module inherits enclosing imports" do
    source = """
    defmodule HeringWP29Nested.ImportOuter do
      import Kernel, except: [if: 2]
      import HeringWP27Fixtures.OtherKernelMacro, only: [if: 2]

      def outer(x), do: if(x, do: :outer_yes, else: :outer_no)

      defmodule ImportChild do
        def inherited(x), do: if(x, do: :child_yes, else: :child_no)
      end

      def sibling(x), do: if(x, do: :sibling_yes, else: :sibling_no)
    end
    """

    modules = [HeringWP29Nested.ImportOuter, HeringWP29Nested.ImportOuter.ImportChild]
    outer_line = line_of(source, "def outer")
    child_line = line_of(source, "def inherited")
    sibling_line = line_of(source, "def sibling")

    call = fn ->
      {
        apply(HeringWP29Nested.ImportOuter, :outer, [true]),
        apply(HeringWP29Nested.ImportOuter.ImportChild, :inherited, [false]),
        apply(HeringWP29Nested.ImportOuter, :sibling, [true])
      }
    end

    expected = baseline(source, modules, call)

    {actual, instrumented, _counts} =
      instrumented(source, "test/fixtures/wp29_nested_import.ex", call)

    assert actual == expected

    assert unsupported_lines(instrumented, "branch", "macro expansion") ==
             Enum.sort([outer_line, child_line, sibling_line])

    for line <- [outer_line, child_line, sibling_line] do
      assert Enum.filter(
               instrumented.sites,
               &(&1["kind"] in ["branch", "condition"] and &1["line"] == line)
             ) == []
    end

    assert instrumented.completeness["branch"] == "incomplete"
    assert instrumented.completeness["condition"] == "unknown"
  end

  test "child-local Kernel alias does not leak to a sibling; sibling decisions stay supported" do
    source = """
    defmodule HeringWP29Nested.RestoreOuter do
      def outer(x), do: if(x, do: :outer_yes, else: :outer_no)

      defmodule ShadowChild do
        alias HeringWP27Fixtures.OtherKernelMacro, as: Kernel
        require HeringWP27Fixtures.OtherKernelMacro

        def shadow(x), do: Kernel.if(x, do: :child_yes, else: :child_no)
      end

      def sibling(x), do: if(x, do: :sibling_yes, else: :sibling_no)
    end
    """

    modules = [HeringWP29Nested.RestoreOuter, HeringWP29Nested.RestoreOuter.ShadowChild]
    outer_line = line_of(source, "def outer")
    shadow_line = line_of(source, "def shadow")
    sibling_line = line_of(source, "def sibling")

    call = fn ->
      {
        apply(HeringWP29Nested.RestoreOuter, :outer, [true]),
        apply(HeringWP29Nested.RestoreOuter.ShadowChild, :shadow, [false]),
        apply(HeringWP29Nested.RestoreOuter, :sibling, [false])
      }
    end

    expected = baseline(source, modules, call)

    {actual, instrumented, counts} =
      instrumented(source, "test/fixtures/wp29_nested_restore.ex", call)

    assert actual == expected

    branch_lines =
      instrumented.sites
      |> Enum.filter(&(&1["kind"] == "branch"))
      |> Enum.map(& &1["line"])
      |> Enum.uniq()
      |> Enum.sort()

    assert branch_lines == Enum.sort([outer_line, sibling_line])
    assert site_hits(instrumented.sites, counts, "branch", outer_line, "then") == 1
    assert site_hits(instrumented.sites, counts, "branch", outer_line, "else") == 0
    assert site_hits(instrumented.sites, counts, "branch", sibling_line, "else") == 1
    assert site_hits(instrumented.sites, counts, "branch", sibling_line, "then") == 0
    assert site_hits(instrumented.sites, counts, "condition", outer_line, "true") == 1
    assert site_hits(instrumented.sites, counts, "condition", sibling_line, "false") == 1

    assert unsupported_lines(instrumented, "branch", "macro expansion") == [shadow_line]
    assert instrumented.completeness["branch"] == "incomplete"
    assert instrumented.completeness["condition"] == "unknown"
  end
end
