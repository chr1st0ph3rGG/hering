defmodule Hering.MergeTest do
  use ExUnit.Case, async: true

  alias Hering.{Merge, Report}

  @demo_file %{"path" => "lib/demo.ex", "sha256" => String.duplicate("a", 64)}

  defp site(id, kind, outcome, hits, line \\ 3, column \\ 5) do
    %{
      "id" => id,
      "file" => "lib/demo.ex",
      "line" => line,
      "column" => column,
      "kind" => kind,
      "outcome" => outcome,
      "hits" => hits
    }
  end

  @metrics ~w(line statement function branch condition)

  defp report(sites, opts \\ []) do
    files = Keyword.get(opts, :files, [@demo_file])
    unsupported = Keyword.get(opts, :unsupported, [])
    excluded = Keyword.get(opts, :excluded, [])

    completeness =
      Keyword.get_lazy(opts, :completeness, fn ->
        Map.new(@metrics, fn metric ->
          state =
            if Enum.any?(unsupported, &(&1["kind"] == metric)), do: "incomplete", else: "complete"

          {metric, state}
        end)
      end)

    Report.build(files, sites, unsupported, excluded, completeness)
  end

  defp base_sites(hits_a, hits_b, function_hits) do
    [
      site("branch:then", "branch", "then", hits_a),
      site("branch:else", "branch", "else", hits_b),
      site("function:2:3", "function", nil, function_hits, 2, 3)
    ]
  end

  test "shards sum counts and recompute percentages instead of averaging percentages" do
    shard1 = report(base_sites(100, 0, 1))
    shard2 = report(base_sites(0, 100, 2))

    assert shard1["summary"]["branch"] == %{"covered" => 1, "total" => 2, "percent" => 50.0}
    assert shard2["summary"]["branch"] == %{"covered" => 1, "total" => 2, "percent" => 50.0}

    assert {:ok, merged} = Merge.merge([shard1, shard2])

    hits = Map.new(merged["sites"], &{&1["id"], &1["hits"]})

    assert hits["branch:then"] == 100
    assert hits["branch:else"] == 100
    assert hits["function:2:3"] == 3

    assert merged["summary"]["branch"] == %{"covered" => 2, "total" => 2, "percent" => 100.0}

    assert merged["summary"]["function"] == %{
             "covered" => 1,
             "total" => 1,
             "percent" => 100.0
           }

    assert merged["schema_version"] == 1
    assert merged["files"] == [@demo_file]
    assert merged["unsupported"] == []
    assert merged["excluded"] == []
  end

  test "sums one-sided hits without double counting inventory entries" do
    shard1 = report(base_sites(1, 0, 0))
    shard2 = report(base_sites(0, 1, 1))

    assert {:ok, merged} = Merge.merge([shard1, shard2])
    assert Enum.map(merged["sites"], & &1["hits"]) == [1, 1, 1]
    assert length(merged["sites"]) == 3
  end

  test "merge result is independent of merge order and ignores result metadata" do
    shard1 = Map.put(report(base_sites(1, 0, 1)), "result", "shard-1")
    shard2 = Map.put(report(base_sites(0, 2, 0)), "result", "shard-2")
    shard3 = Map.put(report(base_sites(4, 0, 3)), "result", "shard-3")

    assert {:ok, abc} = Merge.merge([shard1, shard2, shard3])
    assert {:ok, cba} = Merge.merge([shard3, shard2, shard1])
    assert {:ok, bac} = Merge.merge([shard2, shard1, shard3])

    assert abc == cba
    assert abc == bac
    refute Map.has_key?(abc, "result")

    hits = Map.new(abc["sites"], &{&1["id"], &1["hits"]})
    assert hits["branch:then"] == 5
    assert hits["branch:else"] == 2
    assert hits["function:2:3"] == 4
  end

  test "merging a single report canonicalizes it and ignores derived summary percentages" do
    base = report(base_sites(1, 0, 1))

    tampered =
      Map.put(base, "summary", %{"branch" => %{"covered" => 0, "total" => 2, "percent" => 12.3}})

    assert {:ok, merged} = Merge.merge([tampered])
    assert merged == base
  end

  test "mismatched source hashes are rejected" do
    other_file = %{"path" => "lib/demo.ex", "sha256" => String.duplicate("b", 64)}
    shard1 = report(base_sites(1, 0, 1))
    shard2 = report(base_sites(1, 0, 1), files: [other_file])

    assert {:error, {:source_hash_mismatch, "lib/demo.ex", hashes}} =
             Merge.merge([shard1, shard2])

    assert Enum.sort(hashes) == Enum.sort([String.duplicate("a", 64), String.duplicate("b", 64)])
  end

  test "mismatched file sets are rejected" do
    extra_file = %{"path" => "lib/extra.ex", "sha256" => String.duplicate("c", 64)}
    shard1 = report(base_sites(1, 0, 1))
    shard2 = report(base_sites(1, 0, 1), files: [@demo_file, extra_file])

    assert {:error, {:file_set_mismatch, "lib/extra.ex"}} = Merge.merge([shard1, shard2])
  end

  test "conflicting unsupported or excluded metadata is rejected" do
    unsupported = [
      %{
        "file" => "lib/demo.ex",
        "line" => 1,
        "column" => 1,
        "kind" => "condition",
        "reason" => "guard"
      }
    ]

    included = [
      %{
        "file" => "lib/demo.ex",
        "line" => 9,
        "column" => 1,
        "kind" => "statement",
        "reason" => "gen"
      }
    ]

    shard1 = report(base_sites(1, 0, 1))
    shard2 = report(base_sites(1, 0, 1), unsupported: unsupported)
    assert {:error, {:metadata_conflict, "unsupported"}} = Merge.merge([shard1, shard2])

    shard3 = report(base_sites(1, 0, 1), excluded: included)
    assert {:error, {:metadata_conflict, "excluded"}} = Merge.merge([shard1, shard3])

    shard4 = report(base_sites(1, 0, 1), unsupported: unsupported, excluded: included)

    shard5 =
      report(base_sites(1, 0, 1), unsupported: Enum.reverse(unsupported), excluded: included)

    assert {:ok, _} = Merge.merge([shard4, shard5])
  end

  test "inventory mismatches and duplicate IDs are rejected" do
    shard1 = report(base_sites(1, 0, 1))

    different_outcome = [
      site("branch:then", "branch", "then", 1),
      site("branch:else", "branch", "evaluated", 0),
      site("function:2:3", "function", nil, 1, 2, 3)
    ]

    shard2 = report(different_outcome)

    assert {:error, {:inventory_mismatch, _}} = Merge.merge([shard1, shard2])

    fewer = report(Enum.take(base_sites(1, 0, 1), 2))
    assert {:error, {:inventory_mismatch, "function:2:3"}} = Merge.merge([shard1, fewer])

    duplicate =
      Map.update!(shard1, "sites", fn sites -> sites ++ [List.first(sites)] end)

    assert {:error, {:duplicate_site_id, _}} = Merge.merge([duplicate])
  end

  test "invalid reports and counters are rejected" do
    assert {:error, :no_reports} = Merge.merge([])
    assert {:error, {:invalid_report, _}} = Merge.merge([:not_a_report])

    shard = report(base_sites(1, 0, 1))

    assert {:error, {:unsupported_schema_version, 2}} =
             Merge.merge([%{shard | "schema_version" => 2}])

    bad_hits =
      Map.update!(shard, "sites", fn [first | rest] ->
        [%{first | "hits" => -1} | rest]
      end)

    assert {:error, {:invalid_hits, _, -1}} = Merge.merge([bad_hits])

    float_hits =
      Map.update!(shard, "sites", fn [first | rest] ->
        [%{first | "hits" => 1.5} | rest]
      end)

    assert {:error, {:invalid_hits, _, 1.5}} = Merge.merge([float_hits])
  end

  test "merge aggregates completeness conservatively and rejects malformed completeness" do
    complete = Map.new(~w(line statement function branch condition), &{&1, "complete"})
    unknown = Map.new(~w(line statement function branch condition), &{&1, "unknown"})
    incomplete = Map.put(complete, "branch", "incomplete")

    shard_complete = report(base_sites(1, 0, 1), completeness: complete)
    shard_unknown = report(base_sites(0, 1, 1), completeness: unknown)
    shard_incomplete = report(base_sites(1, 1, 1), completeness: incomplete)

    assert {:ok, merged_complete} = Merge.merge([shard_complete, shard_complete])
    assert merged_complete["schema_version"] == 1
    assert merged_complete["completeness"] == complete

    assert {:ok, merged_unknown} = Merge.merge([shard_complete, shard_unknown])
    assert merged_unknown["completeness"] == unknown

    assert {:ok, merged_incomplete} =
             Merge.merge([shard_complete, shard_unknown, shard_incomplete])

    assert merged_incomplete["completeness"] ==
             Map.new(complete, fn {metric, _} ->
               state = if metric == "branch", do: "incomplete", else: "unknown"
               {metric, state}
             end)

    assert {:ok, reordered} = Merge.merge([shard_incomplete, shard_unknown, shard_complete])
    assert reordered == merged_incomplete

    missing_completeness = Map.delete(shard_complete, "completeness")
    assert {:error, {:invalid_report, _}} = Merge.merge([missing_completeness])

    bad_value = Map.put(shard_complete, "completeness", Map.put(complete, "line", "probably"))
    assert {:error, {:invalid_report, _}} = Merge.merge([bad_value])

    bad_key = Map.put(shard_complete, "completeness", Map.delete(complete, "condition"))
    assert {:error, {:invalid_report, _}} = Merge.merge([bad_key])

    unsupported_shard = report(base_sites(1, 0, 1), unsupported: [location("condition", "guard")])
    contradicted = Map.put(unsupported_shard, "completeness", complete)
    assert {:error, {:invalid_report, _}} = Merge.merge([contradicted])
  end

  defp location(kind, reason) do
    %{
      "file" => "lib/demo.ex",
      "line" => 1,
      "column" => 1,
      "kind" => kind,
      "reason" => reason
    }
  end

  test "canonical validation rejects malformed metadata and valid shard aggregation stays order independent" do
    scope = %{"mode" => "files", "files" => ["lib/demo.ex"]}
    unsupported = [location("condition", "guard")]

    shard1 =
      report(base_sites(1, 0, 1), unsupported: unsupported)
      |> Report.put_provenance(scope)

    shard2 =
      report(base_sites(0, 2, 2), unsupported: unsupported)
      |> Report.put_provenance(scope)

    assert {:ok, forward} = Merge.merge([shard1, shard2])
    assert {:ok, reverse} = Merge.merge([shard2, shard1])
    assert forward == reverse
    assert forward["provenance"] == shard1["provenance"]

    malformed = [
      Map.put(shard1, "files", [%{"path" => "lib/demo.ex", "sha256" => "not-hex"}]),
      Map.update!(shard1, "sites", fn [first | rest] -> [Map.delete(first, "kind") | rest] end),
      Map.put(shard1, "unsupported", [
        %{"file" => "../escape", "line" => 1, "column" => 1, "kind" => "branch", "reason" => "x"}
      ]),
      Map.put(shard1, "excluded", [
        %{"file" => "lib/demo.ex", "line" => 0, "column" => 1, "kind" => "line", "reason" => "x"}
      ]),
      Map.put(shard1, "provenance", %{"schema_version" => 1}),
      put_in(shard1, ["provenance", "snapshot", "identity"], String.duplicate("0", 64))
    ]

    for bad <- malformed do
      assert {:error, {:invalid_report, _message}} = Merge.merge([bad])
    end
  end

  test "merge preserves identical provenance and rejects provenance or config mismatch" do
    scope = %{"mode" => "files", "files" => ["lib/demo.ex"]}

    shard1 =
      report(base_sites(1, 0, 1))
      |> Report.put_provenance(scope)

    shard2 =
      report(base_sites(0, 1, 1))
      |> Report.put_provenance(scope)

    assert {:ok, merged} = Merge.merge([shard1, shard2])
    assert merged["provenance"] == shard1["provenance"]

    wrong_config =
      report(base_sites(1, 0, 1))
      |> Report.put_provenance(scope,
        instrumentation: Map.put(Report.instrumentation_identity(), "version", "999")
      )

    assert {:error, {:provenance_mismatch, "instrumentation"}} =
             Merge.merge([shard1, wrong_config])

    roots_scope = %{"mode" => "roots", "roots" => ["lib"]}

    roots_shard =
      report(base_sites(1, 0, 1))
      |> Report.put_provenance(roots_scope)

    assert {:error, {:provenance_mismatch, "scope"}} = Merge.merge([shard1, roots_shard])

    no_provenance = report(base_sites(1, 0, 1))
    assert {:error, {:provenance_mismatch, "provenance"}} = Merge.merge([shard1, no_provenance])
  end

  test "merge preserves separate-reference instrumentation identity and snapshot" do
    scope = %{"mode" => "files", "files" => ["lib/demo.ex"]}
    instrumentation = Report.instrumentation_identity(:separate_cover_reference)

    shard1 =
      report(base_sites(1, 0, 1))
      |> Report.put_provenance(scope, instrumentation: instrumentation)

    shard2 =
      report(base_sites(0, 2, 2))
      |> Report.put_provenance(scope, instrumentation: instrumentation)

    assert shard1["provenance"] == shard2["provenance"]

    assert {:ok, merged} = Merge.merge([shard1, shard2])

    assert merged["provenance"] == shard1["provenance"]
    assert merged["provenance"]["instrumentation"] == instrumentation
    assert Report.snapshot_identity(merged) == Report.snapshot_identity(shard1)

    hits = Map.new(merged["sites"], &{&1["id"], &1["hits"]})
    assert hits["branch:then"] == 1
    assert hits["branch:else"] == 2
    assert hits["function:2:3"] == 3
  end

  describe "build metadata merge" do
    test "identical build metadata is preserved independently of shard order" do
      scope = %{"mode" => "files", "files" => ["lib/demo.ex"]}
      build = merge_build_identity()

      shard1 =
        report(base_sites(1, 0, 1)) |> Report.put_provenance(scope) |> Report.put_build(build)

      shard2 =
        report(base_sites(0, 1, 1)) |> Report.put_provenance(scope) |> Report.put_build(build)

      assert {:ok, forward} = Merge.merge([shard1, shard2])
      assert {:ok, reverse} = Merge.merge([shard2, shard1])
      assert forward == reverse
      assert forward["build"] == build
    end

    test "legacy shards without build remain compatible" do
      scope = %{"mode" => "files", "files" => ["lib/demo.ex"]}

      shard1 = report(base_sites(1, 0, 1)) |> Report.put_provenance(scope)
      shard2 = report(base_sites(0, 1, 1)) |> Report.put_provenance(scope)

      assert {:ok, merged} = Merge.merge([shard1, shard2])
      refute Map.has_key?(merged, "build")
    end

    test "mismatched or mixed build metadata fails closed deterministically" do
      scope = %{"mode" => "files", "files" => ["lib/demo.ex"]}
      build = merge_build_identity()
      base = report(base_sites(1, 0, 1)) |> Report.put_provenance(scope)

      runtime_changed =
        merge_build_identity(
          runtime: Map.put(build["context"]["runtime"], "elixir", "0.0.0-test")
        )

      assert {:error, {:build_mismatch, "runtime"}} =
               Merge.merge([
                 Report.put_build(base, build),
                 Report.put_build(base, runtime_changed)
               ])

      hering_changed =
        merge_build_identity(hering: Map.put(build["context"]["hering"], "version", "999.0.0"))

      assert {:error, {:build_mismatch, "hering"}} =
               Merge.merge([
                 Report.put_build(base, build),
                 Report.put_build(base, hering_changed)
               ])

      lock_changed =
        merge_build_identity(
          lock: %{
            "status" => "present",
            "sha256" => String.duplicate("a", 64),
            "path_dependencies_untracked" => false
          }
        )

      assert {:error, {:build_mismatch, "lock"}} =
               Merge.merge([Report.put_build(base, build), Report.put_build(base, lock_changed)])

      config_changed =
        merge_build_identity(
          mix_config: %{
            deps: [],
            elixirc_options: [debug_info: false],
            erlc_options: [],
            consolidate_protocols: true
          }
        )

      assert {:error, {:build_mismatch, "compile_config"}} =
               Merge.merge([
                 Report.put_build(base, build),
                 Report.put_build(base, config_changed)
               ])

      assert {:error, {:build_mismatch, "build"}} =
               Merge.merge([Report.put_build(base, build), base])

      malformed = Map.put(base, "build", Map.put(build, "fingerprint", String.duplicate("0", 64)))

      assert {:error, {:invalid_report, _message}} = Merge.merge([malformed])
    end
  end

  defp merge_build_identity(opts \\ []) do
    defaults = [
      project_root: System.tmp_dir!(),
      mix_config: %{
        deps: [],
        elixirc_options: [debug_info: true],
        erlc_options: [],
        consolidate_protocols: true
      },
      lock: %{"status" => "absent", "path_dependencies_untracked" => false}
    ]

    Report.build_identity(Keyword.merge(defaults, opts))
  end
end
