defmodule JasonSmokeTest do
  use ExUnit.Case, async: false

  @compile_time_value Jason.encode!(%{compile_time: true, source: :jason_smoke})

  test "derived encoder and decoder work with compile-time call marker" do
    assert Jason.decode!(@compile_time_value) == %{"compile_time" => true, "source" => "jason_smoke"}
    assert Jason.decode!(Jason.encode!(%JasonSmoke.Derived{a: 1, b: "x"})) == %{"a" => 1, "b" => "x"}
    assert Jason.decode!("[1,2]") == [1, 2]
  end
end
