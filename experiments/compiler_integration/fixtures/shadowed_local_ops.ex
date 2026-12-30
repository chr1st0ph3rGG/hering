defmodule HeringSpike.ShadowedLocalOps do
  import Kernel, except: [and: 2, or: 2, &&: 2, ||: 2, if: 2, unless: 2]

  defmacro unquote(:and)(left, right) do
    quote do: {:local_and, unquote(left), unquote(right)}
  end

  defmacro unquote(:or)(left, right) do
    quote do: {:local_or, unquote(left), unquote(right)}
  end

  defmacro unquote(:&&)(left, right) do
    quote do: {:local_andand, unquote(left), unquote(right)}
  end

  defmacro unquote(:||)(left, right) do
    quote do: {:local_oror, unquote(left), unquote(right)}
  end

  defmacro unquote(:if)(condition, clauses) do
    quote do: {:local_if, unquote(condition), unquote(Macro.escape(clauses))}
  end

  defmacrop unquote(:unless)(condition, clauses) do
    quote do: {:local_private_unless, unquote(condition), unquote(Macro.escape(clauses))}
  end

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
end
