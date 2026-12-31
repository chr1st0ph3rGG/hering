defmodule JasonSmoke.Derived do
  @derive Jason.Encoder
  defstruct [:a, :b]
end
