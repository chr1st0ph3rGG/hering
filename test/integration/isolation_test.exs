defmodule Hering.IsolationTest do
  use ExUnit.Case, async: false

  @moduletag :integration
  @moduletag timeout: 180_000

  alias Hering.{Report, Session}

  defp hering_root, do: File.cwd!()

  defp write!(dir, rel, content) do
    path = Path.join(dir, rel)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, content)
  end

  defp new_project(name, files) do
    dir =
      Path.join(System.tmp_dir!(), "hering_iso_#{name}_#{System.unique_integer([:positive])}")

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    mix_exs = """
    defmodule HeringIso#{String.replace(name, ~r/[^A-Za-z0-9]/, "")}.MixProject do
      use Mix.Project

      def project do
        [
          app: :hering_iso_#{String.replace(name, ~r/[^A-Za-z0-9]/, "_")},
          version: "0.1.0",
          elixir: "~> 1.18",
          start_permanent: false,
          deps: [{:hering, path: #{inspect(hering_root())}}],
          test_coverage: [tool: Hering.MixAdapter]
        ]
      end

      def application, do: [extra_applications: [:logger]]
    end
    """

    write!(dir, "mix.exs", mix_exs)
    write!(dir, "test/test_helper.exs", "ExUnit.start()\n")

    Enum.each(files, fn {rel, content} -> write!(dir, rel, content) end)
    dir
  end

  defp run_mix_hering(dir, env \\ []) do
    System.cmd("mix", ["hering"], cd: dir, stderr_to_stdout: true, env: env)
  end

  defp report_path(dir), do: Path.join(dir, "cover/hering.json")

  defp write_stale_report!(dir) do
    path = report_path(dir)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, JSON.encode!(%{"stale" => true}) <> "\n")
    path
  end

  defp read_report!(dir) do
    report = report_path(dir) |> File.read!() |> JSON.decode!()
    assert report["schema_version"] == 1
    assert is_map(report["completeness"])
    assert Report.validate!(report) == report
    report
  end

  test "parallel same-module workers are isolated and leave the caller VM untouched" do
    host_source = "defmodule HeringIsolation.Same do\n  def value, do: :host\nend\n"
    [{module, _binary}] = Code.compile_string(host_source)

    on_exit(fn ->
      :code.purge(module)
      :code.delete(module)
    end)

    assert apply(HeringIsolation.Same, :value, []) == :host

    source_a = """
    defmodule HeringIsolation.Same do
      def value, do: :alpha

      def classify(n) do
        if n > 0, do: :pos, else: :neg
      end
    end
    """

    source_b = String.replace(source_a, ":alpha", ":beta")

    make_project = fn name, value ->
      new_project(name, [
        {"lib/same.ex", String.replace(source_a, ":alpha", value)},
        {"test/same_test.exs",
         """
         defmodule HeringIsolation.SameTest do
           use ExUnit.Case, async: true

           test "same module has project-local behaviour" do
             assert HeringIsolation.Same.value() == #{value}
             assert HeringIsolation.Same.classify(1) == :pos
           end
         end
         """}
      ])
    end

    dir_a = make_project.("parallel_a", ":alpha")
    dir_b = make_project.("parallel_b", ":beta")
    assert source_a != source_b

    task_a = Task.async(fn -> run_mix_hering(dir_a) end)
    task_b = Task.async(fn -> run_mix_hering(dir_b) end)
    {out_a, status_a} = Task.await(task_a, 120_000)
    {out_b, status_b} = Task.await(task_b, 120_000)

    assert status_a == 0, out_a
    assert status_b == 0, out_b
    assert apply(HeringIsolation.Same, :value, []) == :host

    report_a = read_report!(dir_a)
    report_b = read_report!(dir_b)

    hash_a = Base.encode16(:crypto.hash(:sha256, source_a), case: :lower)
    hash_b = Base.encode16(:crypto.hash(:sha256, source_b), case: :lower)
    assert Enum.any?(report_a["files"], &(&1["path"] == "lib/same.ex" and &1["sha256"] == hash_a))
    assert Enum.any?(report_b["files"], &(&1["path"] == "lib/same.ex" and &1["sha256"] == hash_b))
    refute report_a["files"] == report_b["files"]

    for report <- [report_a, report_b] do
      value_sites =
        Enum.filter(report["sites"], &(&1["kind"] == "function" and &1["line"] == 2))

      assert length(value_sites) == 1
      assert hd(value_sites)["hits"] == 1
    end
  end

  test "failed and throwing tests publish a fresh report atomically over stale output" do
    dir =
      new_project("failing", [
        {"lib/counter.ex", "defmodule HeringIsoFailing.Counter do\n  def value, do: :ok\nend\n"},
        {"test/failing_test.exs",
         """
         defmodule HeringIsoFailingTest do
           use ExUnit.Case, async: true

           test "fails" do
             assert HeringIsoFailing.Counter.value() == :ok
             assert false
           end

           test "throws" do
             throw(:boom)
           end
         end
         """}
      ])

    stale_path = write_stale_report!(dir)
    assert File.exists?(stale_path)

    {output, status} = run_mix_hering(dir)

    assert status != 0, output
    assert output =~ "Failed" or output =~ "failure"
    assert File.exists?(report_path(dir))
    refute File.read!(report_path(dir)) == JSON.encode!(%{"stale" => true}) <> "\n"

    report = read_report!(dir)

    assert Enum.any?(report["sites"], fn site ->
             site["kind"] == "function" and site["hits"] > 0
           end)
  end

  test "worker timeout removes stale output and a later run succeeds" do
    dir =
      new_project("timeout", [
        {"lib/slow.ex", "defmodule HeringIsoTimeout.Slow do\n  def value, do: :ok\nend\n"},
        {"test/slow_test.exs",
         """
         defmodule HeringIsoTimeoutTest do
           use ExUnit.Case, async: true

           test "hangs" do
             HeringIsoTimeout.Slow.value()
             Process.sleep(:infinity)
           end
         end
         """}
      ])

    write_stale_report!(dir)
    started = System.monotonic_time(:millisecond)

    {output, status} =
      run_mix_hering(dir, [{"HERING_WORKER_TIMEOUT_MS", "1500"}])

    elapsed = System.monotonic_time(:millisecond) - started

    assert status != 0, output
    assert elapsed < 15_000
    assert output =~ ~r/time.*out/i
    refute File.exists?(report_path(dir))

    good_dir =
      new_project("after_timeout", [
        {"lib/counter.ex",
         "defmodule HeringIsoAfterTimeout.Counter do\n  def value, do: :ok\nend\n"},
        {"test/counter_test.exs",
         """
         defmodule HeringIsoAfterTimeoutTest do
           use ExUnit.Case, async: true

           test "works" do
             assert HeringIsoAfterTimeout.Counter.value() == :ok
           end
         end
         """}
      ])

    {good_output, good_status} = run_mix_hering(good_dir)
    assert good_status == 0, good_output
    read_report!(good_dir)
  end

  test "worker crash and partial compilation do not publish stale reports and later runs recover" do
    crash_dir =
      new_project("crash", [
        {"lib/counter.ex", "defmodule HeringIsoCrash.Counter do\n  def value, do: :ok\nend\n"},
        {"test/crash_test.exs",
         """
         defmodule HeringIsoCrashTest do
           use ExUnit.Case, async: true

           test "crashes the worker BEAM" do
             HeringIsoCrash.Counter.value()
             System.halt(3)
           end
         end
         """}
      ])

    write_stale_report!(crash_dir)
    {crash_output, crash_status} = run_mix_hering(crash_dir)
    assert crash_status == 3, crash_output
    refute File.exists?(report_path(crash_dir))

    partial_dir =
      new_project("partial", [
        {"lib/broken.ex", "defmodule HeringIsoPartial.Broken do\n  def oops( do\nend\n"},
        {"test/placeholder_test.exs",
         "defmodule HeringIsoPartialTest do\n  use ExUnit.Case\n  test \"placeholder\", do: :ok\nend\n"}
      ])

    write_stale_report!(partial_dir)
    {partial_output, partial_status} = run_mix_hering(partial_dir)
    assert partial_status != 0, partial_output
    refute File.exists?(report_path(partial_dir))
    assert partial_output =~ ~r/compile|syntax|error/i

    good_dir =
      new_project("after_crash", [
        {"lib/counter.ex",
         "defmodule HeringIsoAfterCrash.Counter do\n  def value, do: :ok\nend\n"},
        {"test/counter_test.exs",
         """
         defmodule HeringIsoAfterCrashTest do
           use ExUnit.Case, async: true

           test "works" do
             assert HeringIsoAfterCrash.Counter.value() == :ok
           end
         end
         """}
      ])

    {good_output, good_status} = run_mix_hering(good_dir)
    assert good_status == 0, good_output
    read_report!(good_dir)
  end

  test "thrown fixture is reported as a caught error and leaves no module loaded" do
    source = """
    defmodule HeringThrownFixture do
      def run(_scenario), do: throw(:boom)
    end
    """

    assert {:ok, session} = Session.start_source(source, "lib/thrown_fixture.ex")

    thrown =
      try do
        apply(session.module, :run, ["boom"])
      catch
        kind, reason -> {kind, reason}
      end

    assert thrown == {:throw, :boom}
    assert :ok = Session.stop(session)
    refute :code.is_loaded(HeringThrownFixture)
  end
end
