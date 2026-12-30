defmodule Hering.DiffTest do
  use ExUnit.Case, async: true

  alias Hering.{Diff, Instrumenter, Report}

  @demo_file %{"path" => "lib/demo.ex", "sha256" => String.duplicate("a", 64)}
  @metrics ~w(line statement function branch condition)

  defp complete_completeness, do: Map.new(@metrics, &{&1, "complete"})

  defp write_source!(dir, rel, content) do
    path = Path.join(dir, rel)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, content)
  end

  defp git!(dir, args) do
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

  defp git_diff_fixture(name, path, old_source, new_source, unified) do
    dir =
      Path.join(System.tmp_dir!(), "hering_diff_#{name}_#{System.unique_integer([:positive])}")

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    git!(dir, ["init", "-q"])
    write_source!(dir, path, old_source)
    git!(dir, ["add", path])
    git!(dir, ["commit", "-q", "-m", "old"])
    write_source!(dir, path, new_source)

    diff =
      if unified == :all,
        do: git!(dir, ["diff"]),
        else: git!(dir, ["diff", "--unified=#{unified}"])

    {dir, diff}
  end

  defp source_report(path, source) do
    {:ok, inventory} = Instrumenter.inventory(source, path)

    sites =
      inventory["sites"]
      |> Enum.map(&Map.put(&1, "hits", 1))

    Report.build(
      [Report.file(path, source)],
      sites,
      inventory["unsupported"] || [],
      [],
      inventory["completeness"]
    )
    |> Report.put_provenance(%{"mode" => "files", "files" => [path]})
  end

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
    Report.build(files, sites, [], [], complete_completeness())
  end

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
    result = evaluate(changed_report(), @modified_diff)

    assert result["passed"] == false
    assert result["status"] == "failed"
    assert result["complete"] == true
    assert result["threshold"] == 100

    assert result["failures"] == [
             %{
               "path" => "lib/demo.ex",
               "reason" => "uncovered_changed_site",
               "line" => 3,
               "kind" => "branch",
               "site_id" => "branch:if:else"
             },
             %{
               "path" => "lib/demo.ex",
               "reason" => "uncovered_changed_site",
               "line" => 3,
               "kind" => "condition",
               "site_id" => "condition:flag:false"
             }
           ]

    assert result["out_of_scope_paths"] == []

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

    result = evaluate(report(sites), @removal_only_diff)

    assert result["passed"] == true
    assert result["status"] == "not_applicable"
    assert result["complete"] == true
    assert result["failures"] == []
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
    result = evaluate(report([], []), @deleted_diff)

    assert result["passed"] == true
    assert result["status"] == "not_applicable"
    assert result["complete"] == true
    assert result["failures"] == []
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

    result = evaluate(report(sites, [file]), @rename_only_diff)

    assert result["passed"] == true
    assert result["status"] == "not_applicable"
    assert result["complete"] == true
    assert result["failures"] == []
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

    result = evaluate(report(sites, [file]), @rename_changed_diff)

    assert result["passed"] == true
    assert result["status"] == "passed"
    assert result["complete"] == true
    assert result["failures"] == []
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

    result = evaluate(report(sites), @multiline_diff)

    assert result["passed"] == false
    assert result["status"] == "incomplete"
    assert result["complete"] == false

    assert result["failures"] == [
             %{"path" => "lib/demo.ex", "reason" => "ambiguous_decision_span", "line" => 4},
             %{
               "path" => "lib/demo.ex",
               "reason" => "uncovered_changed_site",
               "line" => 3,
               "kind" => "branch",
               "site_id" => "branch:if:else"
             }
           ]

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

    result = evaluate(report(sites), @no_sites_diff)

    assert result["passed"] == false
    assert result["status"] == "incomplete"
    assert result["complete"] == false
    assert result["changed_sites"] == []

    assert result["failures"] == [
             %{"path" => "lib/demo.ex", "reason" => "ambiguous_decision_span", "line" => 4}
           ]

    assert [entry] = result["files"]
    assert entry["changed_lines"] == [4]
    assert "no_changed_executable_sites" in entry["classifications"]
  end

  test "verified source bytes prove pure comments and blank lines non-executable" do
    old_source = """
    defmodule Demo do
      def run(flag) do
        # note
        if flag, do: :yes, else: :no
      end
    end
    """

    new_source = """
    defmodule Demo do
      def run(flag) do
        # note
        # another note

        if flag, do: :yes, else: :no
      end
    end
    """

    {dir, diff} =
      git_diff_fixture("verified_comments", "lib/demo.ex", old_source, new_source, 0)

    result = evaluate(source_report("lib/demo.ex", new_source), diff, source_root: dir)

    assert result["passed"] == true
    assert result["status"] == "not_applicable"
    assert result["complete"] == true
    assert result["failures"] == []
    assert result["changed_sites"] == []
    assert result["files"] |> hd() |> Map.fetch!("changed_lines") == [4, 5]
  end

  test "comments and blank lines inside literals are not proven non-executable" do
    old_source = """
    defmodule LiteralDemo do
      def run do
        text = \"\"\"
        # fake comment
        line two
        \"\"\"
        text
      end
    end
    """

    new_source = """
    defmodule LiteralDemo do
      def run do
        text = \"\"\"
        # changed comment
        line two
        \"\"\"
        text
      end
    end
    """

    {dir, diff} =
      git_diff_fixture("literal_comments", "lib/literal_demo.ex", old_source, new_source, 0)

    result =
      evaluate(source_report("lib/literal_demo.ex", new_source), diff, source_root: dir)

    assert result["passed"] == false
    assert result["status"] == "incomplete"
    assert result["complete"] == false

    assert Enum.any?(result["failures"], fn failure ->
             failure["path"] == "lib/literal_demo.ex" and
               failure["reason"] == "ambiguous_decision_span" and failure["line"] == 4
           end)
  end

  test "blank lines inside literals are not proven non-executable" do
    old_source = """
    defmodule LiteralBlank do
      def run do
        text = \"\"\"
        line one
        line three
        \"\"\"
        text
      end
    end
    """

    new_source = """
    defmodule LiteralBlank do
      def run do
        text = \"\"\"
        line one

        line three
        \"\"\"
        text
      end
    end
    """

    {dir, diff} =
      git_diff_fixture("literal_blank", "lib/literal_blank.ex", old_source, new_source, 0)

    result =
      evaluate(source_report("lib/literal_blank.ex", new_source), diff, source_root: dir)

    assert result["passed"] == false
    assert result["status"] == "incomplete"
    assert result["complete"] == false

    assert Enum.any?(result["failures"], fn failure ->
             failure["path"] == "lib/literal_blank.ex" and
               failure["reason"] == "ambiguous_decision_span" and failure["line"] == 5
           end)
  end

  test "multiline condition with direct statement site leaves unaccounted branch/condition evidence incomplete" do
    old_source = """
    defmodule Multi do
      def run(a, b) do
        outcome = helper2(
          if a and
               b do
            :yes
          else
            :no
          end
        )
        outcome
      end

      def helper(value), do: {:helper, value}
      def helper2(value), do: {:helper2, value}
    end
    """

    new_source = """
    defmodule Multi do
      def run(a, b) do
        outcome = helper(
          if a and
               b do
            :yes
          else
            :no
          end
        )
        outcome
      end

      def helper(value), do: {:helper, value}
      def helper2(value), do: {:helper2, value}
    end
    """

    {dir, diff} =
      git_diff_fixture("multiline_unaccounted", "lib/multi.ex", old_source, new_source, 0)

    report = source_report("lib/multi.ex", new_source)
    result = evaluate(report, diff, source_root: dir)

    assert result["passed"] == false
    assert result["status"] == "incomplete"
    assert result["complete"] == false

    assert Enum.any?(result["failures"], fn failure ->
             failure["path"] == "lib/multi.ex" and failure["reason"] == "ambiguous_decision_span" and
               failure["line"] == 3
           end)

    assert Enum.any?(result["changed_sites"], &(&1["line"] == 3))
    refute Enum.any?(result["uncovered"], &(&1["line"] == 3))
  end

  test "mixed covered and unclassified changes remain incomplete" do
    old_source = """
    defmodule Mixed do
      def run(flag) do
        if flag, do: :old, else: :no
        value =
          helper(
            flag
          )
        value
      end

      def helper(value), do: value
    end
    """

    new_source = """
    defmodule Mixed do
      def run(flag) do
        if flag, do: :new, else: :no
        value =
          helper(
            true
          )
        value
      end

      def helper(value), do: value
    end
    """

    {dir, diff} = git_diff_fixture("mixed", "lib/mixed.ex", old_source, new_source, 0)
    report = source_report("lib/mixed.ex", new_source)
    result = evaluate(report, diff, source_root: dir)

    assert result["passed"] == false
    assert result["status"] == "incomplete"
    assert result["complete"] == false

    assert Enum.any?(result["failures"], fn failure ->
             failure["path"] == "lib/mixed.ex" and failure["reason"] == "ambiguous_decision_span" and
               failure["line"] == 6
           end)

    assert Enum.any?(result["changed_sites"], &(&1["line"] == 3))
  end

  test "wrong new-side payload or shifted line numbers are rejected against verified source bytes" do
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

    {dir, diff} = git_diff_fixture("payload", "lib/payload.ex", old_source, new_source, 0)
    report = source_report("lib/payload.ex", new_source)

    forged = String.replace(diff, ":new", ":forged")
    refute forged == diff
    wrong_payload = evaluate(report, forged, source_root: dir)
    assert wrong_payload["passed"] == false
    assert wrong_payload["status"] == "incomplete"
    assert wrong_payload["complete"] == false

    assert Enum.any?(wrong_payload["failures"], fn failure ->
             failure["path"] == "lib/payload.ex" and
               failure["reason"] == "source_verification_failed"
           end)

    shifted = Regex.replace(~r/@@ -2 \+2 @@/, diff, "@@ -2 +3 @@")
    refute shifted == diff
    shifted_result = evaluate(report, shifted, source_root: dir)
    assert shifted_result["passed"] == false
    assert shifted_result["status"] == "incomplete"

    assert Enum.any?(shifted_result["failures"], fn failure ->
             failure["path"] == "lib/payload.ex" and
               failure["reason"] == "source_verification_failed"
           end)
  end

  test "real multiline operand change stays incomplete for unified 0, 3 and 20 diffs" do
    old_source = """
    defmodule MultilineArg do
      def run(flag) do
        value =
          helper(
            flag,
            :old
          )
        value
      end

      def helper(a, b), do: {a, b}
    end
    """

    new_source = """
    defmodule MultilineArg do
      def run(flag) do
        value =
          helper(
            flag,
            :changed
          )
        value
      end

      def helper(a, b), do: {a, b}
    end
    """

    report = source_report("lib/multiline_arg.ex", new_source)
    changed_line = 6

    for unified <- [0, 3, 20] do
      {dir, diff} =
        git_diff_fixture(
          "multiline_unique_#{unified}",
          "lib/multiline_arg.ex",
          old_source,
          new_source,
          unified
        )

      result = evaluate(report, diff, source_root: dir)

      assert result["passed"] == false, "unified=#{unified} must not pass"
      assert result["status"] == "incomplete", "unified=#{unified} must be incomplete"
      assert result["complete"] == false

      assert Enum.any?(result["failures"], fn failure ->
               failure["path"] == "lib/multiline_arg.ex" and
                 failure["reason"] == "ambiguous_decision_span" and
                 failure["line"] == changed_line
             end)
    end
  end

  test "changes in files outside the report are classified separately" do
    diff = """
    --- a/README.md
    +++ b/README.md
    @@ -1 +1 @@
    -old docs
    +new docs
    """

    result = evaluate(changed_report(), diff)

    assert result["passed"] == true
    assert result["status"] == "not_applicable"
    assert result["complete"] == true
    assert result["failures"] == []
    assert result["changed_sites"] == []

    for kind <- ~w(line statement function branch condition) do
      assert result["summary"][kind] == %{"covered" => 0, "total" => 0, "percent" => nil}
    end

    assert [entry] = result["files"]
    assert entry["path"] == "README.md"
    assert entry["changed_lines"] == [1]
    assert entry["classifications"] == ["not_in_report"]
  end

  test "empty diffs and deterministic repeated evaluations" do
    empty = evaluate(changed_report(), "")
    assert empty["passed"] == true
    assert empty["status"] == "not_applicable"
    assert empty["complete"] == true
    assert empty["failures"] == []
    assert empty["files"] == []
    assert empty["changed_sites"] == []
    assert empty["classifications"] == ["no_changed_files"]

    assert evaluate(changed_report(), @modified_diff) ==
             evaluate(changed_report(), @modified_diff)
  end

  test "malformed hunks raise ArgumentError" do
    diff = """
    --- a/lib/demo.ex
    +++ b/lib/demo.ex
    @@ -1,2 +1,1 @@
    +only this added line
    """

    assert_raise ArgumentError, ~r/malformed diff/i, fn ->
      evaluate(changed_report(), diff)
    end
  end

  defp covered_changed_report do
    sites = [
      site("branch:if:then", 3, 5, "branch", "then", 1),
      site("branch:if:else", 3, 5, "branch", "else", 1),
      site("condition:flag:true", 3, 10, "condition", "true", 1),
      site("condition:flag:false", 3, 10, "condition", "false", 1),
      site("statement:if", 3, 5, "statement", nil, 1),
      site("statement:done", 4, 5, "statement", nil, 1),
      site("line:3", 3, 5, "line", nil, 1),
      site("line:4", 4, 5, "line", nil, 1)
    ]

    report(sites)
  end

  defp custom_report(sites, unsupported, excluded) do
    completeness =
      Map.new(@metrics, fn metric ->
        state =
          if Enum.any?(unsupported, &(&1["kind"] == metric)), do: "incomplete", else: "complete"

        {metric, state}
      end)

    Report.build([@demo_file], sites, unsupported, excluded, completeness)
  end

  defp custom_report_with_files(sites, files) do
    Report.build(files, sites, [], [], complete_completeness())
  end

  defp location(kind, reason, line) do
    %{"file" => "lib/demo.ex", "line" => line, "column" => 1, "kind" => kind, "reason" => reason}
  end

  test "new file with added lines missing from report is incomplete" do
    diff = """
    --- /dev/null
    +++ b/lib/new.ex
    @@ -0,0 +1 @@
    +defmodule New do
    """

    result = evaluate(changed_report(), diff)

    assert result["passed"] == false
    assert result["status"] == "incomplete"
    assert result["complete"] == false
    assert result["changed_sites"] == []
    assert result["uncovered"] == []
    assert result["summary"]["branch"] == %{"covered" => 0, "total" => 0, "percent" => nil}

    assert result["failures"] == [
             %{"path" => "lib/new.ex", "reason" => "missing_changed_source"}
           ]

    assert [entry] = result["files"]
    assert entry["path"] == "lib/new.ex"
    assert entry["status"] == "added"
    assert entry["changed_lines"] == [1]
    assert entry["changed_site_ids"] == []
    assert entry["classifications"] == ["added_file", "missing_changed_source"]
  end

  test "modified .exs outside report is in default scope and incomplete" do
    diff = """
    --- a/lib/other.exs
    +++ b/lib/other.exs
    @@ -1,1 +1,1 @@
    -old
    +new
    """

    result = evaluate(changed_report(), diff)

    assert result["status"] == "incomplete"
    assert result["complete"] == false
    assert result["passed"] == false

    assert result["failures"] == [
             %{"path" => "lib/other.exs", "reason" => "missing_changed_source"}
           ]

    assert [entry] = result["files"]
    assert entry["classifications"] == ["missing_changed_source"]
  end

  test "rename with added lines into absent destination is incomplete" do
    diff = """
    diff --git a/lib/old.ex b/lib/new.ex
    similarity index 90%
    rename from lib/old.ex
    rename to lib/new.ex
    --- a/lib/old.ex
    +++ b/lib/new.ex
    @@ -1 +1,2 @@
    -old
    +new
    +extra
    """

    result = evaluate(changed_report(), diff)

    assert result["status"] == "incomplete"
    assert result["complete"] == false
    assert result["passed"] == false

    assert result["failures"] == [
             %{"path" => "lib/new.ex", "reason" => "missing_changed_source"}
           ]

    assert [entry] = result["files"]
    assert entry["path"] == "lib/new.ex"
    assert entry["old_path"] == "lib/old.ex"
    assert entry["status"] == "renamed"
    assert entry["changed_lines"] == [1, 2]
    assert entry["classifications"] == ["missing_changed_source", "renamed_file"]
  end

  test "unsupported or excluded entries in a touched in-scope file are incomplete" do
    unsupported = [location("condition", "guard when", 99)]
    excluded = [location("statement", "generated code", 50)]

    result =
      evaluate(
        custom_report(
          [
            site("branch:if:then", 3, 5, "branch", "then", 1),
            site("branch:if:else", 3, 5, "branch", "else", 1),
            site("condition:flag:true", 3, 10, "condition", "true", 1),
            site("condition:flag:false", 3, 10, "condition", "false", 1),
            site("statement:if", 3, 5, "statement", nil, 1),
            site("statement:done", 4, 5, "statement", nil, 1),
            site("line:3", 3, 5, "line", nil, 1),
            site("line:4", 4, 5, "line", nil, 1)
          ],
          unsupported,
          []
        ),
        @modified_diff
      )

    assert result["status"] == "incomplete"
    assert result["complete"] == false
    assert result["passed"] == false
    assert result["uncovered"] == []
    assert result["summary"]["branch"] == %{"covered" => 2, "total" => 2, "percent" => 100.0}

    assert result["failures"] == [
             %{
               "path" => "<report>",
               "reason" => "report_completeness_incomplete",
               "kind" => "condition",
               "completeness" => "incomplete"
             },
             %{
               "path" => "lib/demo.ex",
               "reason" => "unsupported_in_changed_file",
               "line" => 99,
               "column" => 1,
               "kind" => "condition",
               "original_reason" => "guard when"
             }
           ]

    assert [entry] = result["files"]

    assert entry["classifications"] == [
             "changed_executable_sites",
             "unsupported_in_changed_file"
           ]

    excluded_result =
      evaluate(
        custom_report(
          [
            site("branch:if:then", 3, 5, "branch", "then", 1),
            site("branch:if:else", 3, 5, "branch", "else", 1),
            site("condition:flag:true", 3, 10, "condition", "true", 1),
            site("condition:flag:false", 3, 10, "condition", "false", 1),
            site("statement:if", 3, 5, "statement", nil, 1),
            site("statement:done", 4, 5, "statement", nil, 1),
            site("line:3", 3, 5, "line", nil, 1),
            site("line:4", 4, 5, "line", nil, 1)
          ],
          [],
          excluded
        ),
        @modified_diff
      )

    assert excluded_result["status"] == "incomplete"
    assert excluded_result["complete"] == false
    assert excluded_result["passed"] == false

    assert excluded_result["failures"] == [
             %{
               "path" => "lib/demo.ex",
               "reason" => "excluded_in_changed_file",
               "line" => 50,
               "column" => 1,
               "kind" => "statement",
               "original_reason" => "generated code"
             }
           ]

    # Explicit exact-path exclusion is visible as out_of_scope, not coverage
    # success, and removes the excluded insufficiency.
    scoped_out =
      evaluate(
        custom_report([], [], excluded),
        @modified_diff,
        out_of_scope_paths: ["lib/demo.ex"]
      )

    assert scoped_out["status"] == "not_applicable"
    assert scoped_out["complete"] == true
    assert scoped_out["passed"] == true
    assert scoped_out["failures"] == []
    assert scoped_out["changed_sites"] == []
    assert scoped_out["out_of_scope_paths"] == ["lib/demo.ex"]

    for kind <- ~w(line statement function branch condition) do
      assert scoped_out["summary"][kind] == %{"covered" => 0, "total" => 0, "percent" => nil}
    end

    assert [entry] = scoped_out["files"]
    assert entry["classifications"] == ["out_of_scope"]
    assert entry["changed_site_ids"] == []
  end

  test "exact-path out_of_scope opt-out for .exs test files is not coverage success" do
    diff = """
    --- /dev/null
    +++ b/test/demo_test.exs
    @@ -0,0 +1 @@
    +defmodule DemoTest do
    """

    missing = evaluate(changed_report(), diff)
    assert missing["status"] == "incomplete"

    assert missing["failures"] == [
             %{"path" => "test/demo_test.exs", "reason" => "missing_changed_source"}
           ]

    scoped_out =
      evaluate(changed_report(), diff, out_of_scope_paths: ["test/demo_test.exs"])

    assert scoped_out["status"] == "not_applicable"
    assert scoped_out["complete"] == true
    assert scoped_out["passed"] == true
    assert scoped_out["failures"] == []
    assert scoped_out["out_of_scope_paths"] == ["test/demo_test.exs"]

    assert [entry] = scoped_out["files"]
    assert entry["classifications"] == ["added_file", "out_of_scope"]

    wrong_opt_out =
      evaluate(changed_report(), diff, out_of_scope_paths: ["test/other_test.exs"])

    assert wrong_opt_out["status"] == "incomplete"

    assert wrong_opt_out["failures"] == [
             %{"path" => "test/demo_test.exs", "reason" => "missing_changed_source"}
           ]
  end

  test "multiline heuristic with all covered hits remains incomplete" do
    sites = [
      site("branch:if:then", 3, 5, "branch", "then", 1),
      site("branch:if:else", 3, 5, "branch", "else", 1)
    ]

    result = evaluate(report(sites), @multiline_diff)

    assert result["passed"] == false
    assert result["status"] == "incomplete"
    assert result["complete"] == false
    assert result["uncovered"] == []
    assert result["summary"]["branch"] == %{"covered" => 2, "total" => 2, "percent" => 100.0}

    assert result["failures"] == [
             %{"path" => "lib/demo.ex", "reason" => "ambiguous_decision_span", "line" => 4}
           ]
  end

  test "covered changed sites only pass with complete status" do
    result = evaluate(covered_changed_report(), @modified_diff)

    assert result["passed"] == true
    assert result["status"] == "passed"
    assert result["complete"] == true
    assert result["failures"] == []
    assert result["uncovered"] == []

    assert result["summary"]["branch"] == %{"covered" => 2, "total" => 2, "percent" => 100.0}
    assert result["summary"]["condition"] == %{"covered" => 2, "total" => 2, "percent" => 100.0}
  end

  test "multiple files with one measured pass and one missing source are incomplete regardless of order" do
    demo = %{"path" => "lib/demo.ex", "sha256" => String.duplicate("a", 64)}

    sites = [
      site("branch:if:then", 1, 1, "branch", "then", 1),
      site("branch:if:else", 1, 1, "branch", "else", 1)
    ]

    first = """
    --- a/lib/demo.ex
    +++ b/lib/demo.ex
    @@ -1,1 +1,1 @@
    -old
    +new
    """

    second = """
    --- /dev/null
    +++ b/lib/new.ex
    @@ -0,0 +1 @@
    +defmodule New do
    """

    report = custom_report_with_files(sites, [demo])

    result = evaluate(report, first <> second)
    reversed = evaluate(report, second <> first)

    assert result == reversed
    assert result["status"] == "incomplete"
    assert result["complete"] == false
    assert result["passed"] == false
    assert result["failures"] == [%{"path" => "lib/new.ex", "reason" => "missing_changed_source"}]

    assert length(result["changed_sites"]) == 2
    assert result["summary"]["branch"] == %{"covered" => 2, "total" => 2, "percent" => 100.0}
    assert Enum.map(result["files"], & &1["path"]) == ["lib/demo.ex", "lib/new.ex"]
  end

  test "corrupted reports raise ArgumentError before parsing the diff" do
    corrupted = Map.delete(changed_report(), "sites")

    assert_raise ArgumentError, ~r/report/i, fn ->
      evaluate(corrupted, "this is not a diff")
    end

    bad_summary = put_in(changed_report(), ["summary", "branch", "total"], 999)

    assert_raise ArgumentError, ~r/summary|report/i, fn ->
      evaluate(bad_summary, "malformed diff")
    end
  end

  test "binary diff section in scope is incomplete" do
    diff = """
    diff --git a/lib/demo.ex b/lib/demo.ex
    Binary files a/lib/demo.ex and b/lib/demo.ex differ
    """

    result = evaluate(changed_report(), diff)

    assert result["status"] == "incomplete"
    assert result["complete"] == false
    assert result["passed"] == false

    assert result["failures"] == [
             %{"path" => "lib/demo.ex", "reason" => "unsupported_binary_diff"}
           ]

    assert [entry] = result["files"]
    assert entry["classifications"] == ["unsupported_binary_diff"]
  end

  test "invalid options are rejected" do
    assert_raise ArgumentError, ~r/keyword/i, fn ->
      apply(Diff, :evaluate, [changed_report(), @modified_diff, "not a keyword"])
    end

    assert_raise ArgumentError, ~r/unknown/i, fn ->
      evaluate(changed_report(), @modified_diff, bogus: true)
    end

    assert_raise ArgumentError, ~r/out_of_scope|unsafe|invalid/i, fn ->
      evaluate(changed_report(), @modified_diff, out_of_scope_paths: "../escape.ex")
    end

    assert_raise ArgumentError, ~r/list/i, fn ->
      evaluate(changed_report(), @modified_diff, out_of_scope_paths: "lib/demo.ex")
    end
  end

  test "malformed, ambiguous and unsafe diffs are rejected without silent recovery" do
    assert_raise ArgumentError, ~r/unrecognized line/i, fn ->
      evaluate(changed_report(), "this is garbage\n")
    end

    assert_raise ArgumentError, ~r/malformed diff/i, fn ->
      evaluate(changed_report(), "--- a/lib/demo.ex\n+++ b/lib/demo.ex\n@@ bad @@\n")
    end

    assert_raise ArgumentError, ~r/unsafe|invalid/i, fn ->
      evaluate(
        changed_report(),
        "--- a/lib/demo.ex\n+++ b/../evil.ex\n@@ -1 +1 @@\n+evil\n"
      )
    end

    assert_raise ArgumentError, ~r/ambiguous|malformed diff/i, fn ->
      evaluate(
        changed_report(),
        "--- \"a/lib/demo.ex\"\n+++ \"b/lib/demo.ex\"\n@@ -1 +1 @@\n+x\n"
      )
    end

    assert_raise ArgumentError, ~r/missing file markers/i, fn ->
      evaluate(
        changed_report(),
        "diff --git a/lib/demo.ex b/lib/demo.ex\n@@ -1 +1 @@\n+x\n"
      )
    end

    assert_raise ArgumentError, ~r/inconsistent paths/i, fn ->
      evaluate(
        changed_report(),
        "--- a/lib/one.ex\n+++ b/lib/two.ex\n@@ -1 +1 @@\n-x\n+y\n"
      )
    end

    assert_raise ArgumentError, ~r/malformed diff/i, fn ->
      evaluate(
        changed_report(),
        "diff --git a/lib/demo.ex b/lib/demo.ex\nGIT binary patch\nliteral 0\n"
      )
    end
  end

  test "diff completeness cannot exceed report completeness evidence" do
    unknown =
      Map.new(~w(line statement function branch condition), &{&1, "unknown"})

    result =
      evaluate(
        Map.put(covered_changed_report(), "completeness", unknown),
        @modified_diff
      )

    assert result["changed_sites"] != []
    assert result["uncovered"] == []
    assert result["complete"] == false
    assert result["passed"] == false
    assert result["status"] == "incomplete"
    assert result["completeness"] == unknown

    unknown_failures =
      Enum.filter(result["failures"], &(&1["reason"] == "report_completeness_unknown"))

    assert length(unknown_failures) == 5

    assert Enum.all?(unknown_failures, fn failure ->
             failure["path"] == "<report>" and failure["completeness"] == "unknown"
           end)

    incomplete_completeness =
      Map.put(covered_changed_report()["completeness"], "branch", "incomplete")

    incomplete_result =
      evaluate(
        Map.put(covered_changed_report(), "completeness", incomplete_completeness),
        @modified_diff
      )

    assert incomplete_result["complete"] == false
    assert incomplete_result["passed"] == false
    assert incomplete_result["status"] == "incomplete"

    assert [
             %{
               "reason" => "report_completeness_incomplete",
               "kind" => "branch",
               "completeness" => "incomplete"
             }
           ] =
             Enum.filter(
               incomplete_result["failures"],
               &(&1["reason"] == "report_completeness_incomplete")
             )
  end

  test "bare unified diff without target snapshot is rejected and mismatch fails closed" do
    report = ensure_provenance(changed_report())

    assert_raise ArgumentError, ~r/source_root or :snapshot/, fn ->
      Diff.evaluate(report, @modified_diff)
    end

    mismatch =
      Diff.evaluate(report, @modified_diff, snapshot: String.duplicate("0", 64))

    assert mismatch["passed"] == false
    assert mismatch["status"] == "incomplete"
    assert mismatch["complete"] == false
    assert mismatch["target_snapshot"]["verified"] == false

    assert Enum.any?(
             mismatch["failures"],
             &(&1["path"] == "<report>" and &1["reason"] == "snapshot_mismatch")
           )
  end
end
