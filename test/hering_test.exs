defmodule HeringTest do
  use ExUnit.Case, async: true

  test "version/0 returns a semantic version binary" do
    version = Hering.version()

    assert is_binary(version)
    assert version =~ ~r/^\d+\.\d+\.\d+/
  end
end
