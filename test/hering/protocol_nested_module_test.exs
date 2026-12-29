defmodule Hering.ProtocolNestedModuleTest do
  use ExUnit.Case, async: false

  alias Hering.Instrumenter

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
end
