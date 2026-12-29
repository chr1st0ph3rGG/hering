defmodule HeringContract.Decisions do
  def run("then"), do: choose(true)
  def run("else"), do: choose(false)
  def run("short_skip"), do: both(false)
  def run("short_eval"), do: both(true)

  def choose(flag) do
    if flag, do: "yes", else: "no"
  end

  def both(flag) do
    flag and rhs()
  end

  defp rhs, do: true
end

