defmodule LineFixture.Unused do
  @compile :line_coverage

  def never(x) do
    if x > 0 do
      :positive
    else
      :non_positive
    end
  end
end

defmodule LineFixture.SameLine do
  @compile :line_coverage

  def both(x) do
    a = x + 1; b = x + 2
    a + b
  end

  def two_clauses_on_one_line(x) when is_integer(x), do: x + 1
  def two_clauses_on_one_line(_x), do: :other
end

defmodule LineFixture.MultilineConditions do
  @compile :line_coverage

  def classify(x, y) do
    cond do
      x > 0 and
          y > 0 ->
        :both_positive

      x < 0 ->
        :negative

      true ->
        :other
    end
  end
end

defmodule LineFixture.CaseGuards do
  @compile :line_coverage

  def pick(value) when is_integer(value) do
    case value do
      n when n > 10 -> :large
      0 -> :zero
      n when n < 0 -> :negative
      _ -> :small
    end
  end

  def pick(_other), do: :unsupported
end

defmodule LineFixture.ShortCircuitExceptions do
  @compile :line_coverage

  def short_and(left, right) do
    _ = left && right
    :and_done
  end

  def short_or(left, right) do
    _ = left || right
    :or_done
  end

  def short_and_false do
    _ = false && raise("must not evaluate")
    :and_done
  end

  def short_or_true do
    _ = true || raise("must not evaluate")
    :or_done
  end

  def safe_div(a, b) do
    try do
      {:ok, div(a, b)}
    rescue
      ArithmeticError -> :division_by_zero
    end
  end
end

defmodule LineFixture.MacroGenerated do
  @compile :line_coverage

  defmacro twice(expression) do
    quote do
      unquote(expression) * 2
    end
  end

  def generated(x), do: twice(x + 1)

  def runtime_loop(x) do
    helper(x)
  end

  defp helper(0), do: :done

  defp helper(n) do
    :ok
    helper(n - 1)
  end
end
