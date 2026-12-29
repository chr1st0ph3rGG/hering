defmodule Hering.IsolationTest do
  use ExUnit.Case, async: false

  @moduletag :integration
  @moduletag timeout: 180_000

  alias Hering.{Report, Session}
  alias Hering.Execution.PublicationLock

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

  defp stage_dirs(dir) do
    dir
    |> Path.join("cover/.hering-stage-*")
    |> Path.wildcard(match_dot: true)
  end

  defp wait_until(fun, timeout \\ 30_000) do
    deadline = System.monotonic_time(:millisecond) + timeout
    do_wait_until(fun, deadline)
  end

  defp do_wait_until(fun, deadline) do
    cond do
      fun.() ->
        :ok

      System.monotonic_time(:millisecond) >= deadline ->
        flunk("condition not met before timeout")

      true ->
        Process.sleep(20)
        do_wait_until(fun, deadline)
    end
  end

  defp start_mix_hering_port(dir, env \\ []) do
    elixir = System.find_executable("elixir")

    env_vars =
      [{~c"MIX_ENV", ~c"test"}] ++
        Enum.map(env, fn {key, value} ->
          {String.to_charlist(key), String.to_charlist(value)}
        end)

    Port.open({:spawn_executable, elixir}, [
      :binary,
      :exit_status,
      :stderr_to_stdout,
      {:args, ["-S", "mix", "hering"]},
      {:cd, dir},
      {:env, env_vars}
    ])
  end

  defp await_port(port, timeout \\ 120_000) do
    deadline = System.monotonic_time(:millisecond) + timeout
    collect_port(port, [], deadline)
  end

  defp collect_port(port, acc, deadline) do
    remaining = max(deadline - System.monotonic_time(:millisecond), 0)

    receive do
      {^port, {:data, data}} ->
        collect_port(port, [acc, data], deadline)

      {^port, {:exit_status, status}} ->
        close_port(port)
        {status, IO.iodata_to_binary(acc)}
    after
      remaining ->
        close_port(port)
        {:timeout, IO.iodata_to_binary(acc)}
    end
  end

  defp close_port(port) do
    if Port.info(port) != nil, do: Port.close(port)
    :ok
  catch
    _, _ -> :ok
  end

  defp barrier_project(name, opts \\ []) do
    ready =
      Path.join(
        System.tmp_dir!(),
        "hering_barrier_ready_#{name}_#{System.unique_integer([:positive])}"
      )

    release =
      Path.join(
        System.tmp_dir!(),
        "hering_barrier_release_#{name}_#{System.unique_integer([:positive])}"
      )

    on_exit(fn ->
      File.rm(ready)
      File.rm(release)
    end)

    failing? = Keyword.get(opts, :failing, false)

    extra_assert =
      if failing? do
        "assert false"
      else
        "assert true"
      end

    dir =
      new_project(name, [
        {"lib/counter.ex", "defmodule HeringIsoLock.Counter do\n  def value, do: :ok\nend\n"},
        {"test/barrier_test.exs",
         """
         defmodule HeringIsoLock.BarrierTest do
           use ExUnit.Case, async: false

           test "barrier" do
             assert HeringIsoLock.Counter.value() == :ok
             File.write!(#{inspect(ready)}, "ready")

             wait = fn wait ->
               if File.exists?(#{inspect(release)}) do
                 :ok
               else
                 Process.sleep(10)
                 wait.(wait)
               end
             end

             wait.(wait)
             #{extra_assert}
           end
         end
         """}
      ])

    {dir, ready, release}
  end

  defp await_output(port, marker, timeout \\ 15_000) do
    deadline = System.monotonic_time(:millisecond) + timeout
    await_output_loop(port, marker, [], deadline)
  end

  defp await_output_loop(port, marker, acc, deadline) do
    remaining = max(deadline - System.monotonic_time(:millisecond), 0)

    receive do
      {^port, {:data, data}} ->
        output = IO.iodata_to_binary([acc, data])

        if String.contains?(output, marker),
          do: output,
          else: await_output_loop(port, marker, [acc, data], deadline)

      {^port, {:exit_status, status}} ->
        flunk("holder exited early with #{status}: #{IO.iodata_to_binary(acc)}")
    after
      remaining ->
        flunk("holder did not emit #{marker}: #{IO.iodata_to_binary(acc)}")
    end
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
    refute File.dir?(PublicationLock.lock_path(dir))
    assert stage_dirs(dir) == []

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
    refute File.dir?(PublicationLock.lock_path(good_dir))
    assert stage_dirs(good_dir) == []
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
    refute File.dir?(PublicationLock.lock_path(crash_dir))
    assert stage_dirs(crash_dir) == []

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
    refute File.dir?(PublicationLock.lock_path(partial_dir))
    assert stage_dirs(partial_dir) == []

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
    refute File.dir?(PublicationLock.lock_path(good_dir))
    assert stage_dirs(good_dir) == []
  end

  test "parallel same-project controller fails busy without touching owner report or stage" do
    {dir, ready, release} = barrier_project("same_project")
    stale = write_stale_report!(dir)
    port = start_mix_hering_port(dir)

    try do
      assert wait_until(fn ->
               File.exists?(ready) and File.dir?(PublicationLock.lock_path(dir)) and
                 length(stage_dirs(dir)) == 1
             end)

      refute File.exists?(stale)
      stages = stage_dirs(dir)
      owner = PublicationLock.owner(dir)
      assert is_binary(owner["run_id"])

      {contender_output, contender_status} = run_mix_hering(dir)

      assert contender_status == 75, contender_output
      assert contender_output =~ "cover/hering.json is busy"
      assert File.exists?(ready)
      refute File.exists?(stale)
      assert stage_dirs(dir) == stages
      assert File.dir?(PublicationLock.lock_path(dir))
      assert PublicationLock.owner(dir)["run_id"] == owner["run_id"]

      File.write!(release, "go")
      {owner_status, owner_output} = await_port(port)
      assert owner_status == 0, owner_output
      assert owner_output =~ "Hering coverage report: cover/hering.json"

      report = read_report!(dir)
      assert Enum.any?(report["sites"], &(&1["kind"] == "function" and &1["hits"] == 1))
      refute File.dir?(PublicationLock.lock_path(dir))
      assert stage_dirs(dir) == []
    after
      File.write(release, "go")
      close_port(port)
    end
  end

  test "failed concurrent controller cannot delete or replace owner report" do
    {dir, ready, release} = barrier_project("failing_owner", failing: true)
    stale = write_stale_report!(dir)
    port = start_mix_hering_port(dir)

    try do
      assert wait_until(fn ->
               File.exists?(ready) and File.dir?(PublicationLock.lock_path(dir)) and
                 length(stage_dirs(dir)) == 1
             end)

      refute File.exists?(stale)
      stages = stage_dirs(dir)
      owner = PublicationLock.owner(dir)

      {contender_output, contender_status} = run_mix_hering(dir)

      assert contender_status == 75, contender_output
      assert contender_output =~ "cover/hering.json is busy"
      assert stage_dirs(dir) == stages
      assert PublicationLock.owner(dir)["run_id"] == owner["run_id"]
      refute File.exists?(report_path(dir))

      File.write!(release, "go")
      {owner_status, owner_output} = await_port(port)
      assert owner_status != 0, owner_output
      assert owner_output =~ "Failed" or owner_output =~ "failure"

      report = read_report!(dir)
      assert Enum.any?(report["sites"], &(&1["kind"] == "function" and &1["hits"] == 1))
      refute File.dir?(PublicationLock.lock_path(dir))
      assert stage_dirs(dir) == []
    after
      File.write(release, "go")
      close_port(port)
    end
  end

  test "concurrent controller cannot take over staged publication during finalization" do
    dir =
      new_project("finalization_holder", [
        {"lib/counter.ex",
         "defmodule HeringIsoFinalizationHolder.Counter do\n  def value, do: :ok\nend\n"},
        {"test/placeholder_test.exs",
         """
         defmodule HeringIsoFinalizationHolderTest do
           use ExUnit.Case, async: true

           test "placeholder" do
             assert HeringIsoFinalizationHolder.Counter.value() == :ok
           end
         end
         """}
      ])

    release =
      Path.join(
        System.tmp_dir!(),
        "hering_holder_release_#{System.unique_integer([:positive])}"
      )

    on_exit(fn -> File.rm(release) end)

    ebin = Application.app_dir(:hering, "ebin")

    script =
      ~S'''
      root = System.cwd()
      {:ok, lock} = Hering.Execution.PublicationLock.acquire(root, "holder_finalization")
      stage = Path.join([root, "cover", ".hering-stage-holder_finalization"])
      File.mkdir_p!(stage)
      File.write!(Path.join(stage, "status.json"), "{\"run_id\":\"holder_finalization\",\"state\":\"report_ready\"}\n")
      File.write!(Path.join(stage, "hering.json"), "{\"owner\":\"holder\"}\n")
      IO.puts("HOLDER_READY")

      wait = fn wait ->
        if File.exists?(RELEASE_FILE) do
          :ok
        else
          Process.sleep(10)
          wait.(wait)
        end
      end

      wait.(wait)
      Hering.Execution.PublicationLock.release(lock)
      IO.puts("HOLDER_DONE")
      '''
      |> String.replace("RELEASE_FILE", inspect(release))

    holder =
      Port.open({:spawn_executable, System.find_executable("elixir")}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        {:args, ["-pa", ebin, "-e", script]},
        {:cd, dir}
      ])

    try do
      holder_output = await_output(holder, "HOLDER_READY")
      assert holder_output =~ "HOLDER_READY"

      lock = PublicationLock.lock_path(dir)
      stage = Path.join([dir, "cover/.hering-stage-holder_finalization"])
      status_before = File.read!(Path.join(stage, "status.json"))
      assert PublicationLock.owner(dir)["run_id"] == "holder_finalization"

      {contender_output, contender_status} = run_mix_hering(dir)

      assert contender_status == 75, contender_output
      assert contender_output =~ "cover/hering.json is busy"
      assert File.read!(Path.join(stage, "status.json")) == status_before
      assert File.read!(Path.join(stage, "hering.json")) == ~s({"owner":"holder"}\n)
      assert File.dir?(lock)
      assert PublicationLock.owner(dir)["run_id"] == "holder_finalization"
      refute File.exists?(report_path(dir))

      File.write!(release, "go")
      {holder_status, holder_final_output} = await_port(holder)
      assert holder_status == 0, holder_final_output
      assert holder_final_output =~ "HOLDER_DONE"
      refute File.dir?(lock)
    after
      File.write(release, "go")
      close_port(holder)
    end
  end

  test "controller crash releases publication ownership and prevents orphan publication" do
    {dir, ready, release} = barrier_project("crash_controller")
    port = start_mix_hering_port(dir)

    try do
      assert wait_until(fn ->
               File.exists?(ready) and File.dir?(PublicationLock.lock_path(dir)) and
                 length(stage_dirs(dir)) == 1
             end)

      owner = PublicationLock.owner(dir)
      controller_pid = owner["os_pid"]
      assert is_binary(controller_pid)

      {_kill_output, 0} = System.cmd("kill", ["-KILL", controller_pid])
      {controller_status, _output} = await_port(port)
      assert controller_status != 0
      refute File.exists?(report_path(dir))
      assert File.dir?(PublicationLock.lock_path(dir))

      # The worker watchdog removes the orphan's staging directory and halts it
      # deterministically after the controller disappears.
      assert wait_until(fn -> stage_dirs(dir) == [] end)

      new_source =
        "defmodule HeringIsoLock.Counter do\n  def value, do: :ok\n  def extra, do: :extra\nend\n"

      File.write!(Path.join(dir, "lib/counter.ex"), new_source)
      File.write!(release, "go")

      {recovery_output, recovery_status} = run_mix_hering(dir)
      assert recovery_status == 0, recovery_output

      report = read_report!(dir)
      hash = Base.encode16(:crypto.hash(:sha256, new_source), case: :lower)

      assert Enum.any?(
               report["files"],
               &(&1["path"] == "lib/counter.ex" and &1["sha256"] == hash)
             )

      assert Enum.any?(
               report["sites"],
               &(&1["kind"] == "function" and &1["line"] == 3 and &1["hits"] == 0)
             )

      refute File.dir?(PublicationLock.lock_path(dir))
      assert stage_dirs(dir) == []
    after
      File.write!(release, "go")
      close_port(port)
    end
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
