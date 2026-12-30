defmodule LineFixture.MultiModulesA do
  @compile :line_coverage
  def value, do: :a
end

defmodule LineFixture.MultiModulesB do
  @compile :line_coverage
  def value, do: :b
end
