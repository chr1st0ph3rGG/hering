defmodule Hering.ReportTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  alias Hering.{MixAdapter, Report, Runtime, Session, Site}

  @demo_file %{"path" => "lib/demo.ex", "sha256" => String.duplicate("a", 64)}
  @complete_build_metrics Map.new(~w(line statement function branch condition), &{&1, "complete"})

  defp site(attrs) do
    Map.merge(
      %{
        "id" => "branch:lib/demo.ex:3:5:then",
        "file" => "lib/demo.ex",
        "line" => 3,
        "column" => 5,
        "kind" => "branch",
        "outcome" => "then",
        "hits" => 0
      },
      attrs
    )
  end

  test "same-line branches with one hit and one zero give 1/2 = 50%" do
    sites = [
      site(%{"id" => "b1", "outcome" => "then", "hits" => 1}),
      site(%{"id" => "b2", "outcome" => "else", "hits" => 0})
    ]

    report = Report.build([@demo_file], sites, [], [])

    assert report["schema_version"] == 1
    assert report["summary"]["branch"] == %{"covered" => 1, "total" => 2, "percent" => 50.0}
    assert report["summary"]["line"] == %{"covered" => 0, "total" => 0, "percent" => nil}
    assert report["summary"]["statement"] == %{"covered" => 0, "total" => 0, "percent" => nil}
    assert report["summary"]["function"] == %{"covered" => 0, "total" => 0, "percent" => nil}
    assert report["summary"]["condition"] == %{"covered" => 0, "total" => 0, "percent" => nil}
    assert length(report["sites"]) == 2
    assert report["unsupported"] == []
    assert report["excluded"] == []
  end

  test "empty inventory has null percentages for every metric" do
    report = Report.build([@demo_file], [], [], [])

    for kind <- ~w(line statement function branch condition) do
      assert report["summary"][kind] == %{"covered" => 0, "total" => 0, "percent" => nil}
    end
  end

  test "covered counts are exact integers, percent is derived only" do
    sites =
      for {outcome, hits} <- [{"a", 0}, {"b", 2}, {"c", 1}] do
        site(%{"id" => outcome, "outcome" => outcome, "hits" => hits})
      end

    report = Report.build([@demo_file], sites, [], [])

    assert report["summary"]["branch"] == %{
             "covered" => 2,
             "total" => 3,
             "percent" => 200 / 3
           }

    assert Enum.all?(report["sites"], fn s -> is_integer(s["hits"]) end)
  end

  test "duplicate site IDs are rejected" do
    a = site(%{"id" => "dup", "outcome" => "then"})
    b = site(%{"id" => "dup", "outcome" => "else", "hits" => 1})

    assert_raise ArgumentError, ~r/duplicate site id/i, fn ->
      Report.build([@demo_file], [a, b], [], [])
    end
  end

  test "site IDs are deterministic for the same source location" do
    id1 = Site.id("branch", "lib/demo.ex", 8, 5, "then")
    id2 = Site.id("branch", "lib/demo.ex", 8, 5, "then")
    id3 = Site.id("branch", "lib/demo.ex", 8, 5, "else")
    id4 = Site.id("branch", "lib/demo.ex", 8, 5, "then", 1)

    assert id1 == id2
    assert id1 != id3
    assert id1 != id4
    assert is_binary(id1)
  end

  test "site structs and maps normalize to the same canonical entries" do
    struct_site = %Site{
      id: "b1",
      file: "lib/demo.ex",
      line: 3,
      column: 5,
      kind: "branch",
      outcome: "then",
      hits: 4
    }

    from_map = site(%{"id" => "b1", "hits" => 4})
    report = Report.build([@demo_file], [struct_site], [], [])
    assert report["sites"] == [from_map]

    from_struct = Report.build([@demo_file], [struct_site], [], [])
    assert from_struct == report
  end

  test "output is deterministic regardless of input order" do
    files = [%{"path" => "lib/z.ex", "sha256" => String.duplicate("b", 64)}, @demo_file]

    sites = [
      site(%{"id" => "s3", "line" => 9, "outcome" => "else", "hits" => 1}),
      site(%{"id" => "s1", "line" => 3, "outcome" => "then", "hits" => 0}),
      site(%{"id" => "s2", "line" => 3, "outcome" => "else", "hits" => 2})
    ]

    unsupported = [
      %{
        "file" => "lib/demo.ex",
        "line" => 12,
        "column" => 1,
        "kind" => "condition",
        "reason" => "guard expression"
      }
    ]

    excluded = [
      %{
        "file" => "lib/demo.ex",
        "line" => 20,
        "column" => 3,
        "kind" => "statement",
        "reason" => "generated"
      }
    ]

    report1 = Report.build(files, sites, unsupported, excluded)
    report2 = Report.build(Enum.reverse(files), Enum.reverse(sites), unsupported, excluded)
    assert report1 == report2

    assert Enum.map(report1["files"], & &1["path"]) == ["lib/demo.ex", "lib/z.ex"]
    assert Enum.map(report1["sites"], & &1["id"]) == ["s2", "s1", "s3"]
  end

  test "file entries use relative POSIX paths and SHA256 digests" do
    content = "defmodule Demo do\nend\n"
    expected = :crypto.hash(:sha256, content) |> Base.encode16(case: :lower)

    entry = Report.file("lib/demo.ex", content)
    assert entry == %{"path" => "lib/demo.ex", "sha256" => expected}

    assert_raise ArgumentError, ~r/relative/i, fn -> Report.file("/abs/demo.ex", content) end
    assert_raise ArgumentError, ~r/relative/i, fn -> Report.file("../demo.ex", content) end
    assert_raise ArgumentError, ~r/relative/i, fn -> Report.file("lib\\demo.ex", content) end
    assert_raise ArgumentError, ~r/relative/i, fn -> Report.file("", content) end
    assert_raise ArgumentError, ~r/relative/i, fn -> Report.file("./demo.ex", content) end

    assert_raise ArgumentError, ~r/sha256/i, fn ->
      Report.build([%{"path" => "lib/demo.ex", "sha256" => "not-a-hash"}], [], [], [])
    end

    assert_raise ArgumentError, ~r/path/i, fn ->
      Report.build([%{"path" => "../demo.ex", "sha256" => String.duplicate("a", 64)}], [], [], [])
    end
  end

  test "invalid metadata is rejected" do
    assert_raise ArgumentError, ~r/site/i, fn ->
      Report.build([@demo_file], [site(%{"hits" => -1})], [], [])
    end

    assert_raise ArgumentError, ~r/site/i, fn ->
      Report.build([@demo_file], [site(%{"hits" => 1.0})], [], [])
    end

    assert_raise ArgumentError, ~r/site/i, fn ->
      Report.build([@demo_file], [site(%{"hits" => true})], [], [])
    end

    assert_raise ArgumentError, ~r/site/i, fn ->
      Report.build([@demo_file], [site(%{"line" => 0})], [], [])
    end

    assert_raise ArgumentError, ~r/site/i, fn ->
      Report.build([@demo_file], [site(%{"column" => -2})], [], [])
    end

    assert_raise ArgumentError, ~r/site/i, fn ->
      Report.build([@demo_file], [site(%{"kind" => "unknown"})], [], [])
    end

    assert_raise ArgumentError, ~r/site/i, fn ->
      Report.build([@demo_file], [site(%{"outcome" => ""})], [], [])
    end

    assert_raise ArgumentError, ~r/site/i, fn ->
      Report.build([@demo_file], [site(%{"outcome" => 1})], [], [])
    end

    assert_raise ArgumentError, ~r/site/i, fn ->
      Report.build([@demo_file], [site(%{"id" => ""})], [], [])
    end

    assert_raise ArgumentError, ~r/site/i, fn ->
      Report.build([@demo_file], [site(%{"file" => "lib/other.ex"})], [], [])
    end

    assert_raise ArgumentError, ~r/site/i, fn ->
      Report.build([@demo_file], [Map.put(site(%{}), "extra", 1)], [], [])
    end

    assert_raise ArgumentError, ~r/file/i, fn ->
      Report.build([@demo_file, @demo_file], [], [], [])
    end

    assert_raise ArgumentError, ~r/unsupported/i, fn ->
      Report.build(
        [@demo_file],
        [],
        [
          %{
            "file" => "lib/demo.ex",
            "line" => 1,
            "column" => 1,
            "kind" => "branch",
            "reason" => ""
          }
        ],
        []
      )
    end

    assert_raise ArgumentError, ~r/excluded/i, fn ->
      Report.build([@demo_file], [], [], [
        %{"file" => "lib/demo.ex", "line" => 1, "column" => 1, "kind" => "statement"}
      ])
    end
  end

  test "write/2 writes deterministic JSON and reports IO errors" do
    report = Report.build([@demo_file], [site(%{"id" => "b1", "hits" => 1})], [], [])
    dir = Path.join(System.tmp_dir!(), "hering-report-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    path = Path.join(dir, "report.json")
    on_exit(fn -> File.rm_rf!(dir) end)

    assert :ok = Report.write(report, path)
    first = File.read!(path)
    assert :ok = Report.write(report, path)
    assert File.read!(path) == first
    assert String.ends_with?(first, "\n")

    decoded = JSON.decode!(first)
    assert decoded == report

    assert {:error, _} = Report.write(report, Path.join([dir, "missing", "report.json"]))
  end

  defp valid_report do
    sites = [
      site(%{"id" => "b1", "outcome" => "then", "hits" => 1}),
      site(%{"id" => "b2", "outcome" => "else", "hits" => 0})
    ]

    Report.build([@demo_file], sites, [], [])
  end

  defp assert_invalid_report(report, message) do
    assert_raise ArgumentError, message, fn -> Report.validate!(report) end
  end

  describe "validate!/1 canonical report" do
    test "accepts canonical reports, normalizes order and preserves optional result" do
      report = valid_report()

      assert Report.validate!(report) == report

      with_result = Map.put(report, "result", %{"scenario" => "then", "value" => nil})
      assert Report.validate!(with_result) == with_result

      empty = Report.build([@demo_file], [], [], [])
      assert Report.validate!(empty) == empty

      assert Enum.all?(empty["summary"], fn {_kind, entry} ->
               entry["total"] == 0 and entry["percent"] == nil
             end)

      unsorted = Map.put(report, "sites", Enum.reverse(report["sites"]))
      assert Report.validate!(unsorted) == report

      metadata = [
        %{
          "file" => "lib/demo.ex",
          "line" => 2,
          "column" => 3,
          "kind" => "condition",
          "reason" => "guard"
        },
        %{
          "file" => "lib/demo.ex",
          "line" => 1,
          "column" => 1,
          "kind" => "branch",
          "reason" => "macro"
        }
      ]

      with_metadata =
        report
        |> Map.put("unsupported", Enum.reverse(metadata))
        |> Map.put("excluded", Enum.reverse(metadata))

      canonical_metadata =
        Enum.sort_by(metadata, &{&1["file"], &1["line"], &1["column"], &1["kind"], &1["reason"]})

      assert Report.validate!(with_metadata) ==
               report
               |> Map.put("unsupported", canonical_metadata)
               |> Map.put("excluded", canonical_metadata)
    end

    test "rejects non-maps and missing or invalid top-level fields" do
      report = valid_report()

      for bad <- [nil, [], "report", 1, true] do
        assert_raise ArgumentError, ~r/expected a map|invalid report/i, fn ->
          Report.validate!(bad)
        end
      end

      assert_invalid_report(Map.delete(report, "schema_version"), ~r/schema_version/i)

      for bad <- [2, 0, "1", 1.0, nil, true] do
        assert_invalid_report(Map.put(report, "schema_version", bad), ~r/schema/i)
      end

      for key <- ~w(files sites unsupported excluded summary) do
        assert_invalid_report(Map.delete(report, key), ~r/#{key}/i)
      end

      for {key, bad_values} <- [
            {"files", [nil, %{}, "lib"]},
            {"sites", [nil, %{}, "not a list"]},
            {"unsupported", [nil, %{}, "x"]},
            {"excluded", [nil, %{}, "x"]},
            {"summary", [nil, [], "x"]}
          ],
          bad <- bad_values do
        assert_invalid_report(Map.put(report, key, bad), ~r/#{key}/i)
      end

      assert_invalid_report(Map.put(report, "extra", 1), ~r/unknown/i)
      assert_invalid_report(Map.put(report, "result", true) |> Map.delete("files"), ~r/files/i)

      atom_keys =
        report
        |> Map.new(fn {key, value} -> {String.to_atom(key), value} end)

      assert Report.validate!(atom_keys) == report
    end

    test "rejects invalid inventory, duplicates, references and metadata" do
      base = valid_report()

      duplicate_sites = Map.update!(base, "sites", fn sites -> sites ++ [List.first(sites)] end)
      assert_invalid_report(duplicate_sites, ~r/duplicate site id/i)

      duplicate_files = Map.put(base, "files", base["files"] ++ base["files"])
      assert_invalid_report(duplicate_files, ~r/duplicate file/i)

      unknown_site_file = put_in(base, ["sites", Access.at(0), "file"], "lib/other.ex")
      assert_invalid_report(unknown_site_file, ~r/unknown file/i)

      location = %{
        "file" => "lib/missing.ex",
        "line" => 1,
        "column" => 1,
        "kind" => "condition",
        "reason" => "guard"
      }

      assert_invalid_report(Map.put(base, "unsupported", [location]), ~r/unknown file/i)
      assert_invalid_report(Map.put(base, "excluded", [location]), ~r/unknown file/i)

      for {field, bad} <- [
            {"id", ""},
            {"id", 1},
            {"file", "../outside.ex"},
            {"file", "/abs/demo.ex"},
            {"file", "lib\\demo.ex"},
            {"line", 0},
            {"line", "3"},
            {"line", 1.0},
            {"column", -1},
            {"column", 2.0},
            {"kind", "unknown"},
            {"outcome", ""},
            {"outcome", 1},
            {"hits", nil},
            {"hits", -1},
            {"hits", 1.0},
            {"hits", "1"},
            {"hits", true}
          ] do
        mutated = put_in(base, ["sites", Access.at(0), field], bad)
        assert_invalid_report(mutated, ~r/site/i)
      end

      assert_invalid_report(
        update_in(base, ["sites"], fn [first | rest] -> [Map.delete(first, "hits") | rest] end),
        ~r/site/i
      )

      assert_invalid_report(
        update_in(base, ["sites"], fn [first | rest] -> [Map.put(first, "extra", 1) | rest] end),
        ~r/site/i
      )

      for bad_file <- [
            %{"path" => "/abs.ex", "sha256" => String.duplicate("a", 64)},
            %{"path" => "lib/demo.ex", "sha256" => "not-a-hash"},
            %{"path" => "lib/demo.ex", "sha256" => String.duplicate("A", 64)},
            %{"path" => "lib/demo.ex", "sha256" => String.duplicate("a", 64), "extra" => 1},
            %{"path" => "lib/demo.ex"},
            "not a file"
          ] do
        assert_invalid_report(Map.put(base, "files", [bad_file]), ~r/file/i)
      end

      for field <- ~w(file line column kind reason) do
        bad_location = Map.delete(location, field)
        assert_invalid_report(Map.put(base, "unsupported", [bad_location]), ~r/unsupported/i)
      end

      assert_invalid_report(
        Map.put(base, "excluded", [
          Map.put(location, "file", "lib/demo.ex") |> Map.delete("reason")
        ]),
        ~r/excluded/i
      )

      assert_invalid_report(
        Map.put(base, "excluded", [
          Map.put(location, "file", "lib/demo.ex") |> Map.put("reason", "")
        ]),
        ~r/excluded/i
      )

      assert_invalid_report(Map.put(base, "unsupported", ["not a map"]), ~r/unsupported/i)
      assert_invalid_report(Map.put(base, "excluded", [nil]), ~r/excluded/i)
    end

    test "rejects missing, unknown, malformed and inconsistent summaries" do
      base = valid_report()

      for metric <- ~w(line statement function branch condition) do
        mutated =
          update_in(base, ["summary"], fn summary -> Map.delete(summary, metric) end)

        assert_invalid_report(mutated, ~r/summary/i)
      end

      unknown_metric =
        put_in(base, ["summary", "mcdc"], %{"covered" => 0, "total" => 0, "percent" => nil})

      assert_invalid_report(unknown_metric, ~r/unknown metric/i)

      for bad_entry <- [nil, 50, "branch", [], %{}] do
        mutated = put_in(base, ["summary", "branch"], bad_entry)
        assert_invalid_report(mutated, ~r/summary/i)
      end

      for key <- ~w(covered total percent) do
        mutated = update_in(base, ["summary", "branch"], &Map.delete(&1, key))
        assert_invalid_report(mutated, ~r/summary/i)
      end

      extra =
        update_in(base, ["summary", "branch"], &Map.put(&1, "extra", 1))

      assert_invalid_report(extra, ~r/summary/i)

      for {key, bad} <- [
            {"total", 2.0},
            {"total", "2"},
            {"total", -1},
            {"total", nil},
            {"total", true},
            {"covered", 3},
            {"covered", -1},
            {"covered", "1"},
            {"covered", 1.0},
            {"percent", "50"},
            {"percent", 50.001},
            {"percent", nil}
          ] do
        mutated = put_in(base, ["summary", "branch", key], bad)
        assert_invalid_report(mutated, ~r/summary/i)
      end

      wrong_covered =
        put_in(base, ["summary", "branch"], %{"covered" => 0, "total" => 2, "percent" => 0.0})

      assert_invalid_report(wrong_covered, ~r/inconsistent with sites/i)

      wrong_total =
        put_in(base, ["summary", "branch"], %{"covered" => 1, "total" => 1, "percent" => 100.0})

      assert_invalid_report(wrong_total, ~r/inconsistent with sites/i)

      zero_with_percent =
        put_in(base, ["summary", "line"], %{"covered" => 0, "total" => 0, "percent" => 0.0})

      assert_invalid_report(zero_with_percent, ~r/summary|percent|null/i)

      empty_sites_with_claims = Map.put(base, "sites", [])
      assert_invalid_report(empty_sites_with_claims, ~r/inconsistent with sites/i)

      zero_claims_negative_total =
        put_in(base, ["summary", "line"], %{"covered" => 1, "total" => 0, "percent" => 100.0})

      assert_invalid_report(zero_claims_negative_total, ~r/summary/i)
    end
  end

  describe "completeness metadata" do
    @metrics ~w(line statement function branch condition)

    defp complete_map, do: Map.new(@metrics, &{&1, "complete"})

    test "build/4 defaults conservatively and never claims complete" do
      unsupported = [
        %{
          "file" => "lib/demo.ex",
          "line" => 1,
          "column" => 1,
          "kind" => "condition",
          "reason" => "guard"
        }
      ]

      report = Report.build([@demo_file], [], unsupported, [])
      assert report["schema_version"] == 1

      assert report["completeness"] == %{
               "line" => "unknown",
               "statement" => "unknown",
               "function" => "unknown",
               "branch" => "unknown",
               "condition" => "incomplete"
             }

      refute "complete" in Map.values(report["completeness"])

      empty = Report.build([@demo_file], [], [], [])
      assert Map.values(empty["completeness"]) |> Enum.uniq() == ["unknown"]
      assert Report.validate!(empty) == empty
    end

    test "build/5 accepts explicit completeness and rejects contradictions and malformed maps" do
      report = Report.build([@demo_file], [], [], [], complete_map())
      assert report["completeness"] == complete_map()
      assert Report.validate!(report) == report

      excluded = [
        %{
          "file" => "lib/demo.ex",
          "line" => 1,
          "column" => 1,
          "kind" => "statement",
          "reason" => "generated"
        }
      ]

      with_excluded = Report.build([@demo_file], [], [], excluded, complete_map())
      assert Report.validate!(with_excluded) == with_excluded

      unsupported = [
        %{
          "file" => "lib/demo.ex",
          "line" => 1,
          "column" => 1,
          "kind" => "condition",
          "reason" => "guard"
        }
      ]

      assert_raise ArgumentError, ~r/contradictory completeness/i, fn ->
        Report.build([@demo_file], [], unsupported, [], complete_map())
      end

      for bad <- [
            Map.delete(complete_map(), "branch"),
            Map.put(complete_map(), "mcdc", "complete"),
            Map.put(complete_map(), "line", "probably"),
            Map.put(complete_map(), "line", true)
          ] do
        assert_raise ArgumentError, ~r/completeness/i, fn ->
          Report.build([@demo_file], [], [], [], bad)
        end
      end

      assert_raise ArgumentError, ~r/completeness/i, fn ->
        Report.build([@demo_file], [], [], [], nil)
      end
    end

    test "validate! requires well-formed completeness metadata" do
      report = valid_report()
      assert Map.has_key?(report, "completeness")

      assert_invalid_report(Map.delete(report, "completeness"), ~r/completeness/i)

      for bad <- [
            nil,
            [],
            "complete",
            Map.delete(report["completeness"], "line"),
            Map.put(report["completeness"], "mcdc", "complete"),
            Map.put(report["completeness"], "line", "maybe"),
            Map.put(report["completeness"], "line", 1)
          ] do
        assert_invalid_report(Map.put(report, "completeness", bad), ~r/completeness/i)
      end

      unsupported_report = Report.build([@demo_file], [], [], [])

      unsupported_report =
        Map.put(unsupported_report, "unsupported", [
          %{
            "file" => "lib/demo.ex",
            "line" => 1,
            "column" => 1,
            "kind" => "branch",
            "reason" => "guard"
          }
        ])

      contradicted = Map.put(unsupported_report, "completeness", complete_map())
      assert_invalid_report(contradicted, ~r/contradictory completeness/i)
    end
  end

  describe "build identity and build freshness" do
    test "same inputs produce stable deterministic build identity without raw secrets/paths" do
      lock_one = """
      %{
        "alpha" => {:hex, :alpha, "1.2.3", "alpha_checksum_secret", [:mix], [:beta], "hexpm", "alpha_inner"},
        "beta" => {:git, "https://user:TOKEN_ONE@example.invalid/beta.git", "abc123", []}
      }
      """

      lock_two = """
      %{
        "beta" => {:git, "https://user:TOKEN_TWO@other.invalid/beta.git", "abc123", []},
        "alpha" => {:hex, :alpha, "1.2.3", "alpha_checksum_secret", [:mix], [:beta], "hexpm", "alpha_inner"}
      }
      """

      root_one = build_root("stable_one", lock_one)
      root_two = build_root("stable_two", lock_two)

      config_one = %{
        deps: [],
        elixirc_options: [debug_info: true, docs: false],
        erlc_options: [],
        consolidate_protocols: true
      }

      config_two = %{
        consolidate_protocols: true,
        erlc_options: [],
        elixirc_options: [docs: false, debug_info: true],
        deps: []
      }

      first = Report.build_identity(project_root: root_one, mix_config: config_one)
      repeated = Report.build_identity(project_root: root_one, mix_config: config_one)
      reordered = Report.build_identity(project_root: root_two, mix_config: config_two)

      assert first == repeated
      assert first == reordered
      assert first["schema_version"] == 1
      assert Regex.match?(~r/\A[0-9a-f]{64}\z/, first["fingerprint"])
      assert first["context"]["lock"]["status"] == "present"
      assert first["context"]["lock"]["path_dependencies_untracked"] == false
      assert first["context"]["compile_config"]["status"] == "available"
      assert first["context"]["runtime"]["elixir"] == System.version()
      assert first["context"]["hering"]["name"] == "hering"

      serialized = JSON.encode!(first)
      refute serialized =~ "TOKEN_ONE"
      refute serialized =~ "TOKEN_TWO"
      refute serialized =~ "example.invalid"
      refute serialized =~ "alpha_checksum_secret"
      refute serialized =~ "debug_info"
      refute serialized =~ root_one
      refute serialized =~ root_two
      refute serialized =~ "mix.lock"
    end

    test "changed runtime, hering, lock or compile config is a deterministic mismatch" do
      root = build_root("mismatch", nil)
      config = build_config()
      identity = Report.build_identity(project_root: root, mix_config: config)
      report = legacy_report() |> Report.put_build(identity)

      assert Report.verify_build(report, identity) == :ok

      runtime_changed =
        Report.build_identity(
          project_root: root,
          mix_config: config,
          runtime: Map.put(identity["context"]["runtime"], "elixir", "0.0.0-test")
        )

      assert Report.verify_build(report, runtime_changed) ==
               {:error, {:build_mismatch, "runtime"}}

      hering_changed =
        Report.build_identity(
          project_root: root,
          mix_config: config,
          hering: Map.put(identity["context"]["hering"], "version", "999.0.0")
        )

      assert Report.verify_build(report, hering_changed) ==
               {:error, {:build_mismatch, "hering"}}

      config_changed =
        Report.build_identity(
          project_root: root,
          mix_config: Map.put(config, :elixirc_options, debug_info: false)
        )

      refute config_changed == identity

      assert Report.verify_build(report, config_changed) ==
               {:error, {:build_mismatch, "compile_config"}}

      locked_root =
        build_root(
          "mismatch_locked",
          ~s(%{"dep" => {:hex, :dep, "1.0.0", "checksum", [:mix], [], "hexpm", "inner"}}\n)
        )

      lock_changed = Report.build_identity(project_root: locked_root, mix_config: config)
      assert lock_changed["context"]["lock"]["status"] == "present"
      assert Report.verify_build(report, lock_changed) == {:error, {:build_mismatch, "lock"}}
    end

    test "legacy, unavailable, untracked path deps and fingerprint tampering fail closed" do
      root = build_root("unavailable", nil)
      config = build_config()
      identity = Report.build_identity(project_root: root, mix_config: config)
      report = legacy_report() |> Report.put_build(identity)

      legacy = legacy_report()
      assert Report.verify_build(legacy, identity) == {:error, :missing_build_identity}

      compile_unavailable =
        Report.build_identity(
          project_root: root,
          mix_config: config,
          compile_config: %{"status" => "unavailable", "reason" => "not_a_mix_project"}
        )

      unavailable_report = legacy_report() |> Report.put_build(compile_unavailable)

      assert Report.verify_build(unavailable_report, identity) ==
               {:error, {:build_unavailable, "compile_config", "not_a_mix_project"}}

      assert Report.verify_build(report, compile_unavailable) ==
               {:error, {:build_unavailable, "compile_config", "not_a_mix_project"}}

      path_config = Map.put(config, :deps, local_dep: [path: "/tmp/very/secret/path"])
      path_identity = Report.build_identity(project_root: root, mix_config: path_config)

      assert path_identity["context"]["lock"] == %{
               "status" => "absent",
               "path_dependencies_untracked" => true
             }

      refute JSON.encode!(path_identity) =~ "/tmp/very/secret/path"
      path_report = legacy_report() |> Report.put_build(path_identity)

      assert Report.verify_build(path_report, path_identity) ==
               {:error, {:build_unavailable, "lock", "path_dependencies_untracked"}}

      malformed = Map.put(identity, "fingerprint", String.duplicate("0", 64))

      assert_raise ArgumentError, ~r/fingerprint does not match/, fn ->
        Report.put_build(legacy_report(), malformed)
      end

      assert_raise ArgumentError, ~r/fingerprint does not match/, fn ->
        Report.validate!(Map.put(report, "build", malformed))
      end

      parsed_lock_root =
        build_root("parse_failed", "%{\"dep\" => bad_call(\"secret\")}\n")

      parse_failed = Report.build_identity(project_root: parsed_lock_root, mix_config: config)
      assert parse_failed["context"]["lock"]["status"] == "unavailable"
      assert parse_failed["context"]["lock"]["reason"] == "unsupported_lock_format"
      refute JSON.encode!(parse_failed) =~ "secret"
    end

    test "put_build preserves legacy validation and source snapshot identity" do
      legacy = legacy_report()
      snapshot = Report.snapshot_identity(legacy)

      identity =
        Report.build_identity(
          project_root: build_root("snapshot", nil),
          mix_config: build_config()
        )

      with_build = Report.put_build(legacy, identity)

      assert with_build["build"] == identity
      assert Report.snapshot_identity(with_build) == snapshot
      assert Report.validate!(with_build)["build"] == identity
      assert Map.delete(Report.validate!(legacy), "build") == legacy
    end

    test "default capture resolves the current Mix project config for its root" do
      identity = Report.build_identity(project_root: File.cwd!())
      assert identity["context"]["compile_config"]["status"] == "available"
    end
  end

  defp build_config do
    %{
      deps: [],
      elixirc_options: [debug_info: true],
      erlc_options: [],
      consolidate_protocols: true
    }
  end

  defp build_root(name, lock_content) do
    dir =
      Path.join(System.tmp_dir!(), "hering_build_#{name}_#{System.unique_integer([:positive])}")

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    if is_binary(lock_content) do
      File.write!(Path.join(dir, "mix.lock"), lock_content)
    end

    dir
  end

  defp legacy_report do
    Report.build([@demo_file], [], [], [], @complete_build_metrics)
    |> Report.put_provenance(%{"mode" => "files", "files" => [@demo_file["path"]]})
  end

  describe "shared finalizer parity" do
    @parity_file "test/fixtures/finalize_parity.ex"

    @parity_source """
    defmodule HeringFinalizeParity do
      def run("hit") do
        if true do
          :ok
        else
          :miss
        end
      end
    end
    """

    test "fixture and adapter finalization produce identical canonical sites, line sums and summary" do
      assert {:ok, session} = Session.start_source(@parity_source, @parity_file)

      fixture_report =
        try do
          result = apply(session.module, :run, ["hit"])
          assert {:ok, report} = Session.finish(session, result)
          report
        after
          Session.stop(session)
        end

      zeroed_sites = Enum.map(fixture_report["sites"], &Map.put(&1, "hits", 0))
      runtime_ids = Enum.reject(zeroed_sites, &(&1["kind"] == "line"))

      {:ok, run} = Runtime.start(Enum.map(runtime_ids, & &1["id"]))

      try do
        Enum.each(runtime_ids, fn site ->
          hits = site_hits(fixture_report, site["id"])
          if hits > 0, do: for(_ <- 1..hits, do: Runtime.hit(run, site["id"]))
        end)

        output =
          Path.join(
            System.tmp_dir!(),
            "hering_finalize_parity_#{System.unique_integer([:positive])}"
          )

        on_exit(fn -> File.rm_rf!(output) end)

        state = %{
          run: run,
          modules: [],
          files: fixture_report["files"],
          sites: zeroed_sites,
          unsupported: fixture_report["unsupported"],
          excluded: fixture_report["excluded"],
          completeness: fixture_report["completeness"],
          scope: fixture_report["provenance"]["scope"]
        }

        assert {:ok, worker_report, _path} =
                 MixAdapter.finish_project(state, output: output, announce: false)

        assert worker_report["sites"] == fixture_report["sites"]

        assert Map.new(worker_report["sites"], &{&1["id"], &1["hits"]}) ==
                 Map.new(fixture_report["sites"], &{&1["id"], &1["hits"]})

        line_sum = fn report ->
          report["sites"]
          |> Enum.filter(&(&1["kind"] == "line"))
          |> Enum.map(& &1["hits"])
          |> Enum.sum()
        end

        assert line_sum.(worker_report) == line_sum.(fixture_report)
        assert worker_report["summary"] == fixture_report["summary"]
        assert worker_report["files"] == fixture_report["files"]
        assert worker_report["provenance"] == fixture_report["provenance"]
        assert Map.delete(fixture_report, "result") == worker_report
      after
        Runtime.stop(run)
      end
    end

    test "active writers mark all five metrics incomplete for legacy finalization" do
      parent = self()

      capture_io(:stderr, fn ->
        report =
          Report.finalize([@demo_file], [], [], [], @complete_build_metrics, %{},
            active_writers: [self()]
          )

        send(parent, {:report, report})
      end)

      assert_received {:report, report}

      assert report["completeness"] ==
               Map.new(~w(line statement function branch condition), &{&1, "incomplete"})
    end

    test "active writers preserve separate reference line completeness" do
      line_sites = [
        %{
          "id" => Site.id("line", "lib/demo.ex", 3, 1, nil),
          "file" => "lib/demo.ex",
          "line" => 3,
          "column" => 1,
          "kind" => "line",
          "outcome" => nil,
          "hits" => 1
        }
      ]

      parent = self()

      capture_io(:stderr, fn ->
        report =
          Report.finalize([@demo_file], [], [], [], @complete_build_metrics, %{},
            active_writers: [self()],
            line_sites: line_sites
          )

        send(parent, {:report, report})
      end)

      assert_received {:report, report}

      assert report["completeness"] == %{
               "line" => "complete",
               "statement" => "incomplete",
               "function" => "incomplete",
               "branch" => "incomplete",
               "condition" => "incomplete"
             }
    end

    test "derive_line_hits sums statement hits per file and line" do
      sites = [
        %{"id" => "s1", "file" => "lib/demo.ex", "line" => 3, "kind" => "statement"},
        %{"id" => "s2", "file" => "lib/demo.ex", "line" => 3, "kind" => "statement"},
        %{"id" => "l3", "file" => "lib/demo.ex", "line" => 3, "kind" => "line"}
      ]

      assert Report.derive_line_hits(sites, %{"s1" => 2, "s2" => 5}) == %{"l3" => 7}
    end
  end

  defp site_hits(report, id) do
    Enum.find_value(report["sites"], 0, fn site ->
      if site["id"] == id, do: site["hits"], else: nil
    end)
  end
end
