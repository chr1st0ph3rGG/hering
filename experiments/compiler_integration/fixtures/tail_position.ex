defmodule HeringSpike.TailPosition do
  alias HeringSpike.Recorder

  def run("tail_recursion"), do: countdown(20000, 0)
  def run("tail_boolean_true"), do: tail_boolean(true)
  def run("tail_boolean_false"), do: tail_boolean(false)

  defp countdown(0, acc), do: acc
  defp countdown(n, acc), do: countdown(n - 1, acc + 1)

  defp tail_boolean(flag) do
    flag and tail_rhs()
  end

  defp tail_rhs do
    Recorder.bump(:tail_rhs)
    true
  end
end
