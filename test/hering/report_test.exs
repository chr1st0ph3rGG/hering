defmodule Hering.ReportTest do
  use ExUnit.Case, async: true

  alias Hering.Report
  alias Hering.Site

  @demo_file %{"path" => "lib/demo.ex", "sha256" => String.duplicate("a", 64)}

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
end
