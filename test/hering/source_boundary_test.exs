defmodule Hering.SourceBoundaryTest do
  use ExUnit.Case, async: true

  alias Hering.{Diff, Report}
  alias Hering.Execution.PublicationLock

  @path "lib/nested/demo.ex"
  @source "# new\n"
  @metrics Map.new(~w(line statement function branch condition), &{&1, "complete"})

  setup do
    tmp =
      Path.join(
        System.tmp_dir!(),
        "hering_source_boundary_#{System.unique_integer([:positive, :monotonic])}"
      )

    root = Path.join(tmp, "checkout")
    other = Path.join(tmp, "other")
    File.mkdir_p!(Path.join(root, "lib/nested"))
    File.mkdir_p!(Path.join(other, "nested"))
    File.write!(Path.join(root, @path), @source)
    File.write!(Path.join(other, "nested/demo.ex"), @source)
    on_exit(fn -> File.rm_rf!(tmp) end)
    %{root: root, other: other}
  end

  defp report(scope) do
    Report.build([Report.file(@path, @source)], [], [], [], @metrics)
    |> Report.put_provenance(scope)
  end

  defp linked_parent!(root, other) do
    path = Path.join(root, "lib")
    File.rm_rf!(path)
    File.ln_s!(other, path)
  end

  test "file scope verifies regular source and rejects linked parent directories", context do
    report = report(%{"mode" => "files", "files" => [@path]})
    assert :ok = Report.verify_sources(report, context.root)

    linked_parent!(context.root, context.other)

    assert {:error, {:symlink_source, _}} = Report.verify_sources(report, context.root)
  end

  test "nested root scope rejects linked ancestor directories", context do
    report = report(%{"mode" => "roots", "roots" => ["lib/nested"]})
    assert :ok = Report.verify_sources(report, context.root)

    linked_parent!(context.root, context.other)

    assert {:error, {:symlink_source, _}} = Report.verify_sources(report, context.root)
  end

  test "diff does not verify a source path through a linked parent", context do
    report = report(%{"mode" => "files", "files" => [@path]})

    diff = """
    diff --git a/lib/nested/demo.ex b/lib/nested/demo.ex
    --- a/lib/nested/demo.ex
    +++ b/lib/nested/demo.ex
    @@ -1 +1 @@
    -# old
    +# new
    """

    assert Diff.evaluate(report, diff, source_root: context.root)["target_snapshot"]["verified"]

    linked_parent!(context.root, context.other)

    result = Diff.evaluate(report, diff, source_root: context.root)
    refute result["target_snapshot"]["verified"]
    refute result["passed"]
    assert Enum.any?(result["failures"], &(&1["reason"] == "symlink_source"))
  end

  test "process metadata lookup requires a canonical positive decimal PID" do
    pid = System.pid()
    assert PublicationLock.process_alive?(pid)

    for invalid <- ["", "0", "+" <> pid, pid <> "/.", "0" <> pid] do
      refute PublicationLock.process_alive?(invalid)
    end
  end
end
