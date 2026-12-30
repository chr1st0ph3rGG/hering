defmodule Hering.DiffIntegrityTest do
  use ExUnit.Case, async: false

  alias Hering.{Diff, Report}

  @metrics ~w(line statement function branch condition)
  defp complete, do: Map.new(@metrics, &{&1, "complete"})

  defp evaluate(report, diff, opts \\ []) do
    report = ensure_provenance(report)
    opts = Keyword.put_new(opts, :snapshot, Report.snapshot_identity(report))
    Diff.evaluate(report, diff, opts)
  end

  defp ensure_provenance(report) do
    if Map.has_key?(report, "provenance") do
      report
    else
      Report.put_provenance(report, %{
        "mode" => "files",
        "files" => Enum.map(report["files"], & &1["path"])
      })
    end
  end

  defp git(dir, args) do
    {output, status} =
      System.cmd("git", args,
        cd: dir,
        stderr_to_stdout: true,
        env: [
          {"GIT_AUTHOR_NAME", "Hering Test"},
          {"GIT_AUTHOR_EMAIL", "hering@example.invalid"},
          {"GIT_COMMITTER_NAME", "Hering Test"},
          {"GIT_COMMITTER_EMAIL", "hering@example.invalid"}
        ]
      )

    assert status == 0, "git #{Enum.join(args, " ")} failed: #{output}"
    output
  end

  defp new_repo do
    dir = Path.join(System.tmp_dir!(), "hering_git_diff_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    git(dir, ["init", "-q"])
    dir
  end

  defp write!(dir, rel, content) do
    path = Path.join(dir, rel)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, content)
  end

  test "real git diff with an unreported new .ex file fails closed and covered/uncovered reports behave" do
    dir = new_repo()

    demo_source = """
    defmodule Demo do
      def run(flag), do: if(flag, do: :a, else: :b)
    end
    """

    new_source = "defmodule New do def run(flag), do: if(flag, do: :a, else: :b) end\n"

    write!(dir, "lib/demo.ex", demo_source)
    git(dir, ["add", "lib/demo.ex"])
    git(dir, ["commit", "-q", "-m", "initial"])

    write!(dir, "lib/new.ex", new_source)
    git(dir, ["add", "lib/new.ex"])
    git(dir, ["commit", "-q", "-m", "add new module"])

    diff = git(dir, ["diff", "HEAD~1", "HEAD"])
    assert diff =~ "diff --git a/lib/new.ex b/lib/new.ex"

    demo_file = Report.file("lib/demo.ex", demo_source)
    new_file = Report.file("lib/new.ex", new_source)

    report_without_new = Report.build([demo_file], [], [], [], complete())

    unreported = evaluate(report_without_new, diff)

    assert unreported["status"] == "incomplete"
    assert unreported["complete"] == false
    assert unreported["passed"] == false
    assert unreported["changed_sites"] == []

    assert unreported["failures"] == [
             %{"path" => "lib/new.ex", "reason" => "missing_changed_source"}
           ]

    branch_sites = [
      %{
        "id" => "branch:new:then",
        "file" => "lib/new.ex",
        "line" => 1,
        "column" => 43,
        "kind" => "branch",
        "outcome" => "then",
        "hits" => 0
      },
      %{
        "id" => "branch:new:else",
        "file" => "lib/new.ex",
        "line" => 1,
        "column" => 43,
        "kind" => "branch",
        "outcome" => "else",
        "hits" => 0
      }
    ]

    report_with_zero_branch =
      Report.build([demo_file, new_file], branch_sites, [], [], complete())

    failed = evaluate(report_with_zero_branch, diff)

    assert failed["status"] == "failed"
    assert failed["complete"] == true
    assert failed["passed"] == false

    assert failed["uncovered"] |> Enum.map(& &1["id"]) |> Enum.sort() == [
             "branch:new:else",
             "branch:new:then"
           ]

    assert failed["failures"] |> Enum.map(& &1["reason"]) |> Enum.uniq() == [
             "uncovered_changed_site"
           ]

    assert Enum.any?(failed["failures"], fn failure ->
             failure["path"] == "lib/new.ex" and failure["line"] == 1 and
               failure["kind"] == "branch" and
               failure["site_id"] in ["branch:new:then", "branch:new:else"]
           end)

    covered_sites = Enum.map(branch_sites, &Map.put(&1, "hits", 1))
    report_covered = Report.build([demo_file, new_file], covered_sites, [], [], complete())

    passed = evaluate(report_covered, diff)

    assert passed["status"] == "passed"
    assert passed["complete"] == true
    assert passed["passed"] == true
    assert passed["failures"] == []
    assert passed["uncovered"] == []

    assert passed["summary"]["branch"] == %{
             "covered" => 2,
             "total" => 2,
             "percent" => 100.0
           }
  end

  test "source_root rejects wrong new-side payload and shifted line numbers with matching provenance" do
    dir = new_repo()

    old_source = """
    defmodule Payload do
      def run(flag), do: if(flag, do: :old, else: :b)
    end
    """

    new_source = """
    defmodule Payload do
      def run(flag), do: if(flag, do: :new, else: :b)
    end
    """

    write!(dir, "lib/payload.ex", old_source)
    git(dir, ["add", "lib/payload.ex"])
    git(dir, ["commit", "-q", "-m", "old"])
    write!(dir, "lib/payload.ex", new_source)

    diff = git(dir, ["diff", "--unified=0"])
    assert diff =~ "+  def run(flag), do: if(flag, do: :new, else: :b)"

    sites = [
      %{
        "id" => "branch:payload:then",
        "file" => "lib/payload.ex",
        "line" => 2,
        "column" => 22,
        "kind" => "branch",
        "outcome" => "then",
        "hits" => 1
      },
      %{
        "id" => "branch:payload:else",
        "file" => "lib/payload.ex",
        "line" => 2,
        "column" => 22,
        "kind" => "branch",
        "outcome" => "else",
        "hits" => 1
      }
    ]

    report =
      Report.build([Report.file("lib/payload.ex", new_source)], sites, [], [], complete())
      |> Report.put_provenance(%{"mode" => "files", "files" => ["lib/payload.ex"]})

    valid = Diff.evaluate(report, diff, source_root: dir)
    assert valid["passed"] == true
    assert valid["status"] == "passed"
    assert valid["failures"] == []
    assert valid["target_snapshot"]["verified"] == true

    forged = String.replace(diff, ":new", ":forged")
    wrong = Diff.evaluate(report, forged, source_root: dir)
    assert wrong["passed"] == false
    assert wrong["status"] == "incomplete"
    assert wrong["target_snapshot"]["verified"] == true

    assert Enum.any?(wrong["failures"], fn failure ->
             failure["path"] == "lib/payload.ex" and
               failure["reason"] == "source_verification_failed"
           end)

    shifted = Regex.replace(~r/@@ -2 \+2 @@/, diff, "@@ -2 +3 @@")
    refute shifted == diff
    shifted_result = Diff.evaluate(report, shifted, source_root: dir)
    assert shifted_result["status"] == "incomplete"
    assert shifted_result["passed"] == false
  end

  test "diff freshness verifies source root, rejects stale/extra trees and requires snapshot or root" do
    dir = new_repo()
    source = "defmodule Fresh do\n  def run(flag), do: if(flag, do: :a, else: :b)\nend\n"
    write!(dir, "lib/fresh.ex", source)
    git(dir, ["add", "lib/fresh.ex"])
    git(dir, ["commit", "-q", "-m", "fresh"])

    files = [Report.file("lib/fresh.ex", source)]

    report =
      Report.build(files, [], [], [], complete())
      |> Report.put_provenance(%{"mode" => "roots", "roots" => ["lib"]})

    diff =
      "--- /dev/null\n+++ b/lib/fresh.ex\n@@ -0,0 +1,3 @@\n+defmodule Fresh do\n+  def run(flag), do: if(flag, do: :a, else: :b)\n+end\n"

    fresh = Diff.evaluate(report, diff, source_root: dir)
    assert fresh["target_snapshot"]["verified"] == true
    assert fresh["target_snapshot"]["source_root"] == dir

    assert_raise ArgumentError, ~r/source_root or :snapshot/, fn ->
      Diff.evaluate(report, diff)
    end

    File.write!(Path.join(dir, "lib/fresh.ex"), "defmodule Fresh do\nend\n")
    stale = Diff.evaluate(report, diff, source_root: dir)
    assert stale["passed"] == false
    assert stale["status"] == "incomplete"
    assert stale["target_snapshot"]["verified"] == false
    assert Enum.any?(stale["failures"], &(&1["reason"] == "source_hash_mismatch"))

    File.write!(Path.join(dir, "lib/fresh.ex"), source)
    File.write!(Path.join(dir, "lib/extra.ex"), "defmodule Extra do\nend\n")
    extra = Diff.evaluate(report, diff, source_root: dir)
    assert extra["status"] == "incomplete"
    assert Enum.any?(extra["failures"], &(&1["reason"] == "extra_source"))

    no_provenance = Map.delete(report, "provenance")
    unverifiable = Diff.evaluate(no_provenance, diff, source_root: dir)
    assert unverifiable["status"] == "incomplete"
    assert Enum.any?(unverifiable["failures"], &(&1["reason"] == "missing_provenance"))
  end
end
