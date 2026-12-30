defmodule HeringSpike.ScopeLeakAlias do
  require HeringSpike.ScopeQualifiedMacros, as: Target

  def run("alias_then"), do: evaluate(true)
  def run("alias_else"), do: evaluate(false)

  defp evaluate(flag) do
    if flag do
      alias HeringSpike.ScopeQualifiedFunctions, as: Target
      Target.pick(:then_value)
    else
      Target.pick(1 && 2)
    end
  end
end
