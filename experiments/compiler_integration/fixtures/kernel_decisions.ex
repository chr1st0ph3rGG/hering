defmodule HeringSpike.KernelDecisions do
  alias HeringSpike.Recorder

  def run("if_true"), do: if(true, do: "yes", else: "no")
  def run("if_false"), do: if(false, do: "yes", else: "no")
  def run("if_truthy_zero"), do: if(0, do: "yes", else: "no")
  def run("unless_true"), do: unless(true, do: :do_branch, else: :else_branch)
  def run("unless_false"), do: unless(false, do: :do_branch, else: :else_branch)
  def run("unless_no_else"), do: unless(true, do: :taken)

  def run("and_true") do
    value = left_true() and right_true()
    {:result, value}
  end

  def run("and_false_skip") do
    value = left_false() and right_true()
    {:result, value}
  end

  def run("and_bad") do
    value = 1 and right_true()
    {:result, value}
  end

  def run("or_skip") do
    value = left_true() or right_true()
    {:result, value}
  end

  def run("or_eval") do
    value = left_false() or right_true()
    {:result, value}
  end

  def run("or_bad") do
    value = 1 or right_true()
    {:result, value}
  end

  def run("truthy_and_zero") do
    value = 0 && :yes
    {:result, value}
  end

  def run("truthy_or_zero") do
    value = 0 || :yes
    {:result, value}
  end

  def run("truthy_and_nil") do
    value = nil && right_value()
    {:result, value}
  end

  def run("case_selected") do
    case 2 do
      1 -> :one
      2 -> :two
      _ -> :other
    end
  end

  def run("cond_selected") do
    flag = Process.get(:spike_cond_flag, false)

    cond do
      flag -> :a
      true -> :b
    end
  end

  def run("pipe_if_true"), do: (true |> if(do: :piped_yes, else: :piped_no))
  def run("remote_kernel_unless"), do: Kernel.unless(false, do: :remote_yes, else: :remote_no)
  def run("same_line_two_ifs"), do: [if(true, do: 1, else: 2), if(false, do: 3, else: 4)]

  def run("rhs_raises") do
    value = left_true() and boom()
    {:result, value}
  end

  defp left_true do
    Recorder.bump(:left)
    Process.get(:spike_left_flag, true)
  end

  defp left_false do
    Recorder.bump(:left)
    Process.get(:spike_left_flag_false, false)
  end

  defp right_true do
    Recorder.bump(:right)
    Process.get(:spike_right_flag, true)
  end

  defp right_value do
    Recorder.bump(:right)
    Process.get(:spike_right_value, :right_value)
  end

  defp boom do
    Recorder.bump(:boom)
    raise "boom"
  end
end
