defmodule HeringSpike.ShadowedImportedOps do
  import Kernel, except: [and: 2, or: 2, &&: 2, ||: 2, if: 2, unless: 2]
  import HeringSpike.CustomOps
  import HeringSpike.DefaultMacros

  def run("and") do
    value = true and false
    {:result, value}
  end

  def run("or") do
    value = true or false
    {:result, value}
  end

  def run("andand") do
    value = 1 && 2
    {:result, value}
  end

  def run("oror") do
    value = false || 3
    {:result, value}
  end

  def run("if") do
    value = if(false, do: :a, else: :b)
    {:result, value}
  end

  def run("unless") do
    value = unless(false, do: :a, else: :b)
    {:result, value}
  end

  def run("default_macro_shape") do
    value = shape_default(1 && 2)
    {:result, value}
  end
end
