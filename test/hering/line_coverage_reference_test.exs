defmodule Hering.LineCoverageReferenceTest do
  use ExUnit.Case, async: true

  alias Hering.LineCoverage.Reference

  @files [
    %{"path" => "lib/a.ex"},
    %{"path" => "lib/b.ex"}
  ]

  @manifest_modules %{
    "Elixir.A" => "lib/a.ex",
    "Elixir.B" => "lib/b.ex"
  }

  describe "validate_manifest/3" do
    test "accepts complete manifest module accounting and ignores outside-scope modules" do
      reference_modules =
        Map.put(@manifest_modules, "outside_erlang_module", "src/outside.erl")

      assert :ok = Reference.validate_manifest(@files, @manifest_modules, reference_modules)
    end

    test "rejects a manifest module missing from the reference inventory" do
      reference_modules = Map.delete(@manifest_modules, "Elixir.B")

      assert {:error, {:missing_reference_module, "Elixir.B"}} =
               Reference.validate_manifest(@files, @manifest_modules, reference_modules)
    end

    test "rejects a reference module mapped to a different source file" do
      reference_modules = Map.put(@manifest_modules, "Elixir.B", "lib/other.ex")

      assert {:error, {:reference_module_file_mismatch, "Elixir.B", "lib/b.ex", "lib/other.ex"}} =
               Reference.validate_manifest(@files, @manifest_modules, reference_modules)
    end

    test "rejects a manifest file without any expected module" do
      manifest_modules = Map.delete(@manifest_modules, "Elixir.B")

      assert {:error, {:missing_reference_file, "lib/b.ex"}} =
               Reference.validate_manifest(@files, manifest_modules, manifest_modules)
    end
  end
end
