defmodule HeringSpike.MacroArgs do
  require HeringSpike.GenMacros
  import HeringSpike.InspectArg
  import HeringSpike.DefaultMacros
  import HeringSpike.DefaultFunctions
  alias HeringSpike.Recorder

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

  def run("imported_shape"), do: shape(1 && 2)
  def run("imported_default_shape"), do: shape_default(1 && 2)
  def run("local_shape"), do: local_shape(1 && 2)
  def run("private_shape"), do: private_shape(1 && 2)
  def run("generated_if_true"), do: HeringSpike.GenMacros.gen_if(true)
  def run("generated_if_false"), do: HeringSpike.GenMacros.gen_if(false)

  def run("imported_default_function") do
    value = compute(left_true() && 2)
    {:result, value}
  end

  def run("local_default_function") do
    value = helper(left_true() && 2)
    {:result, value}
  end

  defp helper(value, factor \\ 3) do
    Recorder.record({:local_default_helper, value, factor})
    value * factor
  end

  defp left_true do
    Recorder.bump(:left)
    Process.get(:spike_macro_left_flag, true)
  end
end
