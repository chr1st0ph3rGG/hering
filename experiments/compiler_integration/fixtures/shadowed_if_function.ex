defmodule HeringSpike.ShadowedIfFunction do
  import Kernel, except: [if: 2, unless: 2]
  import HeringSpike.FunctionConditionals
  alias HeringSpike.Recorder

  def run("if_false") do
    if(false, do: side_effect(:if_do), else: :else)
  end

  def run("unless_true") do
    unless(true, do: side_effect(:unless_do), else: :else)
  end

  defp side_effect(tag) do
    Recorder.record({:side_effect, tag})
    tag
  end
end
