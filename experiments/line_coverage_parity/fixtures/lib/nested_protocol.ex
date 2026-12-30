defmodule LineFixture.Nested do
  defmodule Item do
    defstruct [:name, :count]

    def label(%__MODULE__{name: name}), do: name
  end
end

defprotocol LineFixture.Nested.Protocol do
  @compile :line_coverage
  def describe(value)
end

defimpl LineFixture.Nested.Protocol, for: LineFixture.Nested.Item do
  @compile :line_coverage

  def describe(item) do
    "item:#{item.name}:#{item.count}"
  end
end
