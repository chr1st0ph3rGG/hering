defmodule HeringSpike.GuardsPatterns do
  alias HeringSpike.Recorder

  def run("guard_positive"), do: classify(2)
  def run("guard_zero"), do: classify(0)
  def run("guard_other"), do: classify(:atom)
  def run("guard_error"), do: guarded_math(Process.get(:spike_guard_value, :atom))
  def run("pattern_ok"), do: unwrap({:ok, 7})
  def run("pattern_error"), do: unwrap({:error, :nope})

  defp classify(n) when is_integer(n) and n > 0 do
    Recorder.record(:positive)
    :positive
  end

  defp classify(0) do
    Recorder.record(:zero)
    :zero
  end

  defp classify(_other) do
    Recorder.record(:other)
    :other
  end

  defp guarded_math(a) when a + 1 > 0 do
    :ok
  end

  defp unwrap({:ok, value}) do
    Recorder.record({:unwrap_ok, value})
    value
  end

  defp unwrap({:error, reason}) do
    Recorder.record({:unwrap_error, reason})
    {:error, reason}
  end
end
