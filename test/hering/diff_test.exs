defmodule Hering.DiffTest do
  use ExUnit.Case, async: true

  alias Hering.{Diff, Report}

  @demo_file %{"path" => "lib/demo.ex", "sha256" => String.duplicate("a", 64)}

  defp site(id, line, column, kind, outcome, hits) do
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

  defp report(sites, files \\ [@demo_file]) do
    Report.build(files, sites, [], [])
  end

  defp changed_report do
    sites = [
      site("function:run", 2, 3, "function", nil, 1),
      site("branch:if:then", 3, 5, "branch", "then", 1),
      site("branch:if:else", 3, 5, "branch", "else", 0),
      site("condition:flag:true", 3, 10, "condition", "true", 1),
      site("condition:flag:false", 3, 10, "condition", "false", 0),
      site("statement:if", 3, 5, "statement", nil, 1),
      site("statement:done", 4, 5, "statement", nil, 1),
      site("line:3", 3, 5, "line", nil, 1),
      site("line:4", 4, 5, "line", nil, 1)
    ]

    report(sites)
  end

  @modified_diff """
  --- a/lib/demo.ex
  +++ b/lib/demo.ex
  @@ -1,4 +1,5 @@
   defmodule Demo do
     def run(flag) do
  -    if flag, do: :old, else: :old2
  +    if flag, do: :yes, else: :no
  +    :done
     end
  """

  @removal_only_diff """
  --- a/lib/demo.ex
  +++ b/lib/demo.ex
  @@ -1,4 +1,3 @@
   defmodule Demo do
     def run(flag) do
  -    if flag, do: :yes, else: :no
     end
  """

  @deleted_diff """
  diff --git a/lib/demo.ex b/lib/demo.ex
  deleted file mode 100644
  --- a/lib/demo.ex
  +++ /dev/null
  @@ -1,2 +0,0 @@
  -defmodule Demo do
  -end
  """

  @rename_only_diff """
  diff --git a/lib/old.ex b/lib/new.ex
  similarity index 100%
  rename from lib/old.ex
  rename to lib/new.ex
  """

  @rename_changed_diff """
  diff --git a/lib/old.ex b/lib/new.ex
  similarity index 90%
  rename from lib/old.ex
  rename to lib/new.ex
  --- a/lib/old.ex
  +++ b/lib/new.ex
  @@ -1,2 +1,2 @@
   defmodule Demo do
  -  def old, do: :old
  +  def new, do: :yes
  """

  @multiline_diff """
  --- a/lib/demo.ex
  +++ b/lib/demo.ex
  @@ -1,3 +1,4 @@
   defmodule Demo do
     def run(flag) do
       if flag do
  +      extra_call()
  """

  @no_sites_diff """
  --- a/lib/demo.ex
  +++ b/lib/demo.ex
  @@ -1,3 +1,4 @@
   defmodule Demo do
     def run(flag) do
       # note
  +    # another note
  """

  test "changed branch 1/2 fails the 100% threshold and reports uncovered outcomes" do
    result = Diff.evaluate(changed_report(), @modified_diff)

    assert result["passed"] == false
    assert result["threshold"] == 100

    assert result["summary"]["branch"] == %{
             "covered" => 1,
             "total" => 2,
             "percent" => 50.0
           }

    assert result["summary"]["condition"] == %{
             "covered" => 1,
             "total" => 2,
             "percent" => 50.0
           }

    assert result["summary"]["line"] == %{"covered" => 2, "total" => 2, "percent" => 100.0}

    assert Enum.map(result["uncovered"], & &1["id"]) |> Enum.sort() == [
             "branch:if:else",
             "condition:flag:false"
           ]

    assert Enum.map(result["changed_sites"], & &1["id"]) |> Enum.sort() == [
             "branch:if:else",
             "branch:if:then",
             "condition:flag:false",
             "condition:flag:true",
             "line:3",
             "line:4",
             "statement:done",
             "statement:if"
           ]

    assert [file] = result["files"]
    assert file["path"] == "lib/demo.ex"
    assert file["status"] == "modified"
    assert file["changed_lines"] == [3, 4]
    assert file["classifications"] == ["changed_executable_sites"]

    assert file["changed_site_ids"] |> Enum.sort() ==
             Enum.map(result["changed_sites"], & &1["id"]) |> Enum.sort()

    assert result["classifications"] == ["changed_executable_sites"]
  end

  test "removed lines are not counted even if the report contains sites for them" do
    sites = [
      site("branch:removed:then", 3, 5, "branch", "then", 1),
      site("branch:removed:else", 3, 5, "branch", "else", 0),
      site("line:removed", 3, 5, "line", nil, 1)
    ]

    result = Diff.evaluate(report(sites), @removal_only_diff)

    assert result["passed"] == true
    assert result["changed_sites"] == []
    assert result["uncovered"] == []

    for kind <- ~w(line statement function branch condition) do
      assert result["summary"][kind] == %{"covered" => 0, "total" => 0, "percent" => nil}
    end

    assert [file] = result["files"]
    assert file["status"] == "modified"
    assert file["changed_lines"] == []
    assert file["changed_site_ids"] == []
    assert file["classifications"] == ["no_changed_lines"]
  end

  test "deleted files are explicitly classified as removed" do
    result = Diff.evaluate(report([], []), @deleted_diff)

    assert result["passed"] == true
    assert result["changed_sites"] == []

    assert [file] = result["files"]
    assert file["path"] == "lib/demo.ex"
    assert file["old_path"] == nil
    assert file["status"] == "deleted"
    assert file["changed_lines"] == []
    assert file["classifications"] == ["removed_file"]
    assert result["classifications"] == ["removed_file"]
  end

  test "pure renames are classified and do not count unchanged lines" do
    file = %{"path" => "lib/new.ex", "sha256" => String.duplicate("b", 64)}

    sites = [
      %{
        "id" => "function:new",
        "file" => "lib/new.ex",
        "line" => 2,
        "column" => 3,
        "kind" => "function",
        "outcome" => nil,
        "hits" => 1
      }
    ]

    result = Diff.evaluate(report(sites, [file]), @rename_only_diff)

    assert result["passed"] == true
    assert result["changed_sites"] == []

    assert [entry] = result["files"]
    assert entry["path"] == "lib/new.ex"
    assert entry["old_path"] == "lib/old.ex"
    assert entry["status"] == "renamed"
    assert entry["changed_lines"] == []
    assert entry["classifications"] == ["no_changed_lines", "renamed_file"]
    assert result["classifications"] == ["no_changed_lines", "renamed_file"]
  end

  test "renames with content changes evaluate added lines under the new path" do
    file = %{"path" => "lib/new.ex", "sha256" => String.duplicate("b", 64)}

    sites = [
      %{
        "id" => "function:new",
        "file" => "lib/new.ex",
        "line" => 2,
        "column" => 3,
        "kind" => "function",
        "outcome" => nil,
        "hits" => 1
      }
    ]

    result = Diff.evaluate(report(sites, [file]), @rename_changed_diff)

    assert result["passed"] == true
    assert Enum.map(result["changed_sites"], & &1["id"]) == ["function:new"]

    assert [entry] = result["files"]
    assert entry["path"] == "lib/new.ex"
    assert entry["old_path"] == "lib/old.ex"
    assert entry["status"] == "renamed"
    assert entry["changed_lines"] == [2]
    assert entry["classifications"] == ["changed_executable_sites", "renamed_file"]
  end

  test "multiline decision spans are detected and classified explicitly" do
    sites = [
      site("branch:if:then", 3, 5, "branch", "then", 1),
      site("branch:if:else", 3, 5, "branch", "else", 0)
    ]

    result = Diff.evaluate(report(sites), @multiline_diff)

    assert result["passed"] == false
    assert result["summary"]["branch"]["covered"] == 1
    assert result["summary"]["branch"]["total"] == 2

    assert Enum.map(result["changed_sites"], & &1["id"]) |> Enum.sort() == [
             "branch:if:else",
             "branch:if:then"
           ]

    assert [entry] = result["files"]
    assert entry["changed_lines"] == [4]
    assert entry["classifications"] == ["changed_executable_sites", "multiline_decision_span"]
    assert result["classifications"] == ["changed_executable_sites", "multiline_decision_span"]
  end

  test "changes without executable sites are classified explicitly and pass" do
    sites = [
      site("function:demo", 1, 1, "function", nil, 1),
      site("statement:def", 2, 3, "statement", nil, 1)
    ]

    result = Diff.evaluate(report(sites), @no_sites_diff)

    assert result["passed"] == true
    assert result["changed_sites"] == []
    assert result["summary"]["statement"]["total"] == 0

    assert [entry] = result["files"]
    assert entry["changed_lines"] == [4]
    assert entry["classifications"] == ["no_changed_executable_sites"]
    assert result["classifications"] == ["no_changed_executable_sites"]
  end

  test "changes in files outside the report are classified separately" do
    diff = """
    --- a/README.md
    +++ b/README.md
    @@ -1 +1 @@
    -old docs
    +new docs
    """

    result = Diff.evaluate(changed_report(), diff)

    assert result["passed"] == true
    assert result["changed_sites"] == []

    assert [entry] = result["files"]
    assert entry["path"] == "README.md"
    assert entry["changed_lines"] == [1]
    assert entry["classifications"] == ["not_in_report"]
  end

  test "empty diffs and deterministic repeated evaluations" do
    empty = Diff.evaluate(changed_report(), "")
    assert empty["passed"] == true
    assert empty["files"] == []
    assert empty["changed_sites"] == []
    assert empty["classifications"] == ["no_changed_files"]

    assert Diff.evaluate(changed_report(), @modified_diff) ==
             Diff.evaluate(changed_report(), @modified_diff)
  end

  test "malformed hunks raise ArgumentError" do
    diff = """
    --- a/lib/demo.ex
    +++ b/lib/demo.ex
    @@ -1,2 +1,1 @@
    +only this added line
    """

    assert_raise ArgumentError, ~r/malformed diff/i, fn ->
      Diff.evaluate(changed_report(), diff)
    end
  end
end
