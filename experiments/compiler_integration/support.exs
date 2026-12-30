defmodule HeringSpike.Recorder do
  @moduledoc false
  use Agent

  def start do
    Agent.start_link(fn -> %{events: [], counts: %{}} end, name: __MODULE__)
  end

  def reset do
    Agent.update(__MODULE__, fn _ -> %{events: [], counts: %{}} end)
  end

  def record(event) do
    Agent.update(__MODULE__, fn state ->
      %{state | events: state.events ++ [event]}
    end)

    :ok
  end

  def bump(key) do
    Agent.update(__MODULE__, fn state ->
      %{state | counts: Map.update(state.counts, key, 1, &(&1 + 1))}
    end)

    :ok
  end

  def snapshot do
    Agent.get(__MODULE__, & &1)
  end
end

defmodule HeringSpike.Tracer do
  @moduledoc false

  def start do
    Agent.start_link(fn -> [] end, name: __MODULE__)
  end

  def events do
    Agent.get(__MODULE__, &Enum.reverse/1)
  end

  def clear do
    Agent.update(__MODULE__, fn _ -> [] end)
  end

  def trace(event, env) do
    Agent.update(__MODULE__, fn events ->
      [%{event: event, env: %{module: env.module, line: env.line, file: env.file}} | events]
    end)

    :ok
  end
end

defmodule HeringSpike.ScopeMacros do
  @moduledoc false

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

defmodule HeringSpike.ScopeFunction do
  @moduledoc false
  def pick(value), do: {:function_pick, value}
end

defmodule HeringSpike.ScopeQualifiedMacros do
  @moduledoc false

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

defmodule HeringSpike.ScopeQualifiedFunctions do
  @moduledoc false
  def pick(value), do: {:function_pick, value}
end

defmodule HeringSpike.CustomOps do
  @moduledoc false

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

defmodule HeringSpike.FunctionConditionals do
  @moduledoc false

  def unquote(:if)(condition, clauses) do
    {:function_if, condition, clauses}
  end

  def unquote(:unless)(condition, clauses) do
    {:function_unless, condition, clauses}
  end
end

defmodule HeringSpike.OtherKernel do
  @moduledoc false

  defmacro unquote(:if)(condition, clauses) do
    quote do: {:other_kernel_if, unquote(condition), unquote(Macro.escape(clauses))}
  end

  defmacro unquote(:unless)(condition, clauses) do
    quote do: {:other_kernel_unless, unquote(condition), unquote(Macro.escape(clauses))}
  end
end

defmodule HeringSpike.InspectArg do
  @moduledoc false

  defmacro shape(ast) do
    shape =
      case ast do
        {:&&, _, _} -> :raw_andand
        {:and, _, _} -> :raw_and
        {:||, _, _} -> :raw_oror
        {:or, _, _} -> :raw_or
        {:if, _, _} -> :raw_if
        {:unless, _, _} -> :raw_unless
        _ -> :other
      end

    quote do: unquote(shape)
  end
end

defmodule HeringSpike.DefaultMacros do
  @moduledoc false

  defmacro shape_default(ast, suffix \\ :ok) do
    shape =
      case ast do
        {:&&, _, _} -> :raw_andand
        {:and, _, _} -> :raw_and
        _ -> :other
      end

    quote do: {unquote(shape), unquote(suffix)}
  end
end

defmodule HeringSpike.DefaultFunctions do
  @moduledoc false

  def compute(value, factor \\ 2) do
    HeringSpike.Recorder.record({:default_function, value, factor})
    value * factor
  end
end

defmodule HeringSpike.GenMacros do
  @moduledoc false

  defmacro gen_if(flag) do
    quote do: if(unquote(flag), do: :generated_yes, else: :generated_no)
  end
end
