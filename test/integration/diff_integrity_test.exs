defmodule Hering.DiffIntegrityTest do
  use ExUnit.Case, async: false

  alias Hering.{Diff, Report}

  @metrics ~w(line statement function branch condition)
  defp complete, do: Map.new(@metrics, &{&1, "complete"})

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

    unreported = Diff.evaluate(report_without_new, diff)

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

    failed = Diff.evaluate(report_with_zero_branch, diff)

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

    passed = Diff.evaluate(report_covered, diff)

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
end
