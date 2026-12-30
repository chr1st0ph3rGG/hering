defmodule HeringSpike.ScopeLeakImport do
  def run("import_then"), do: evaluate(true)
  def run("import_else"), do: evaluate(false)
  def run("nested_after"), do: nested()

  defp evaluate(flag) do
    if flag do
      import Kernel, except: [if: 2]
      import HeringSpike.CustomOps, only: [if: 2]
      if(false, do: :then_value, else: :then_else)
    else
      if(true, do: :else_yes, else: :else_no)
    end
  end

  defp nested do
    if true do
      if true do
        import Kernel, except: [if: 2]
        import HeringSpike.CustomOps, only: [if: 2]
        if(false, do: :inner_value, else: :inner_else)
      else
        :inner_else
      end

      if(true, do: :after_nested, else: :nested_else)
    else
      :outer_else
    end
  end
end
