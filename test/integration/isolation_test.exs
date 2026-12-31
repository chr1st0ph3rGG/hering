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

  defp spawn_elixir_script(dir, script) do
    ebin = Application.app_dir(:hering, "ebin")

    Port.open({:spawn_executable, System.find_executable("elixir")}, [
      :binary,
      :exit_status,
      :stderr_to_stdout,
      {:args, ["-pa", ebin, "-e", script]},
      {:cd, dir}
    ])
  end

  defp marker_path(label) do
    Path.join(
      System.tmp_dir!(),
      "hering_wp31_#{label}_#{System.unique_integer([:positive])}"
    )
  end

  defp dead_owner_metadata(run_id) do
    boot_id =
      case File.read("/proc/sys/kernel/random/boot_id") do
        {:ok, body} -> String.trim(body)
        {:error, _reason} -> "unknown-boot"
      end

    %{
      "run_id" => run_id,
      "os_pid" => "999999",
      "boot_id" => boot_id,
      "start_time" => "0"
    }
  end

  defp write_dead_owner_lock!(dir, run_id) do
    lock_dir = PublicationLock.lock_path(dir)
    File.mkdir_p!(lock_dir)

    File.write!(
      Path.join(lock_dir, "owner.json"),
      JSON.encode!(dead_owner_metadata(run_id)) <> "\n"
    )

    lock_dir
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

  test "standalone CLI preserves the explicit equals-form ExUnit seed in both runs" do
    dir =
      new_project("explicit_seed", [
        {"lib/seed.ex",
         "defmodule HeringIsoExplicitSeed.Seed do\n  def value, do: :ok\nend\n"},
        {"test/seed_test.exs",
         """
         defmodule HeringIsoExplicitSeed.SeedTest do
           use ExUnit.Case, async: false

           test "uses the requested seed" do
             assert ExUnit.configuration()[:seed] == 123
             assert HeringIsoExplicitSeed.Seed.value() == :ok
           end
         end
         """}
      ])

    {output, status} =
      System.cmd("mix", ["hering", "--seed=123"],
        cd: dir,
        env: [{"MIX_ENV", "test"}],
        stderr_to_stdout: true
      )

    assert status == 0, output
    assert read_report!(dir)["schema_version"] == 1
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

    assert status == 2, output
    assert output =~ "Failed" or output =~ "failure"
    assert File.exists?(report_path(dir))
    refute File.read!(report_path(dir)) == JSON.encode!(%{"stale" => true}) <> "\n"

    report = read_report!(dir)

    assert Enum.any?(report["sites"], fn site ->
             site["kind"] == "function" and site["hits"] > 0
           end)
  end

  test "abnormal baseline exit after artifact creation publishes no report" do
    dir =
      new_project("baseline_abnormal_exit", [
        {"lib/counter.ex",
         "defmodule HeringIsoBaselineAbnormal.Counter do\n  def value, do: :ok\nend\n"},
        {"test/abnormal_test.exs",
         """
         defmodule HeringIsoBaselineAbnormal.CounterTest do
           use ExUnit.Case, async: false

           test "baseline artifacts then abnormal exit" do
             assert HeringIsoBaselineAbnormal.Counter.value() == :ok

             if String.contains?(
                  System.get_env("HERING_SUITE_RESULT_PATH") || "",
                  "baseline_result.json"
                ) do
               System.at_exit(fn _ -> System.halt(3) end)
             end
           end
         end
         """}
      ])

    write_stale_report!(dir)
    {output, status} = run_mix_hering(dir)

    assert status != 0, output
    refute File.exists?(report_path(dir))
    refute File.dir?(PublicationLock.lock_path(dir))
    assert stage_dirs(dir) == []
  end

  test "abnormal worker exit after staged report is ready publishes no report" do
    dir =
      new_project("worker_abnormal_exit", [
        {"lib/counter.ex",
         "defmodule HeringIsoWorkerAbnormal.Counter do\n  def value, do: :ok\nend\n"},
        {"test/abnormal_test.exs",
         """
         defmodule HeringIsoWorkerAbnormal.CounterTest do
           use ExUnit.Case, async: false

           test "worker artifacts then abnormal exit" do
             assert HeringIsoWorkerAbnormal.Counter.value() == :ok

             if String.contains?(
                  System.get_env("HERING_SUITE_RESULT_PATH") || "",
                  "worker_result.json"
                ) do
               System.at_exit(fn _ -> System.halt(3) end)
             end
           end
         end
         """}
      ])

    write_stale_report!(dir)
    {output, status} = run_mix_hering(dir)

    assert status != 0, output
    refute File.exists?(report_path(dir))
    refute File.dir?(PublicationLock.lock_path(dir))
    assert stage_dirs(dir) == []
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

  test "legacy read-then-rename stale reclaim can steal a live lock (negative control)" do
    dir = new_project("lock_legacy", [])
    write_dead_owner_lock!(dir, "dead_owner")
    observed = PublicationLock.owner(dir)
    assert observed["run_id"] == "dead_owner"

    assert {:ok, live_lock} = PublicationLock.acquire(dir, "live_owner")
    assert PublicationLock.owner(dir)["run_id"] == "live_owner"

    quarantine = PublicationLock.lock_path(dir) <> ".legacy_quarantine"
    assert :ok = File.rename(PublicationLock.lock_path(dir), quarantine)
    refute File.dir?(PublicationLock.lock_path(dir))
    assert File.dir?(quarantine)

    assert :ok = PublicationLock.release(live_lock)
    File.rm_rf!(quarantine)
  end

  test "malformed owner metadata and repeated release cannot affect a later owner" do
    dir = new_project("lock_reuse", [])
    lock_dir = PublicationLock.lock_path(dir)
    File.mkdir_p!(lock_dir)
    File.write!(Path.join(lock_dir, "owner.json"), "{not json")
    assert PublicationLock.owner(dir) == nil

    assert {:ok, first} = PublicationLock.acquire(dir, "same_run_id")
    assert PublicationLock.owner(dir)["run_id"] == "same_run_id"
    assert :ok = PublicationLock.release(first)
    refute File.dir?(lock_dir)
    assert :ok = PublicationLock.release(first)

    assert {:ok, second} = PublicationLock.acquire(dir, "same_run_id")
    assert PublicationLock.owner(dir)["run_id"] == "same_run_id"

    assert :ok = PublicationLock.release(first)
    assert File.dir?(lock_dir)
    assert PublicationLock.owner(dir)["run_id"] == "same_run_id"

    assert {:error, {:publish_busy, owner}} = PublicationLock.acquire(dir, "other_run_id")
    assert owner["run_id"] == "same_run_id"

    assert :ok = PublicationLock.release(second)
    refute File.dir?(lock_dir)
    assert PublicationLock.owner(dir) == nil
  end

  test "simultaneous OS-process admission elects one owner from stale metadata" do
    dir = new_project("lock_race", [])
    write_dead_owner_lock!(dir, "stale_dead_owner")
    stale_report = write_stale_report!(dir)
    stale_stage = Path.join([dir, "cover", ".hering-stage-stale_dead"])
    File.mkdir_p!(stale_stage)
    File.write!(Path.join(stale_stage, "marker"), "stale-stage")

    go = marker_path("go")
    release = marker_path("release")
    winner = marker_path("winner")
    busy = marker_path("busy")

    on_exit(fn ->
      File.rm(go)
      File.rm(release)
      File.rm(winner)
      File.rm(busy)
    end)

    run_ids = for i <- 1..4, do: "race_#{i}"
    ready_files = for id <- run_ids, do: marker_path("ready_#{id}")
    on_exit(fn -> Enum.each(ready_files, &File.rm/1) end)

    ports =
      run_ids
      |> Enum.zip(ready_files)
      |> Enum.map(fn {run_id, ready} ->
        script = """
        root = #{inspect(dir)}
        run_id = #{inspect(run_id)}
        ready = #{inspect(ready)}
        go = #{inspect(go)}
        release = #{inspect(release)}
        winner = #{inspect(winner)}
        busy = #{inspect(busy)}
        File.write!(ready, "ready")
        wait = fn path, wait ->
          if File.exists?(path), do: :ok, else: (Process.sleep(10); wait.(path, wait))
        end

        wait.(go, wait)

        case Hering.Execution.PublicationLock.acquire(root, run_id) do
          {:ok, lock} ->
            File.write!(winner, run_id)
            wait.(release, wait)
            :ok = Hering.Execution.PublicationLock.release(lock)
          {:error, {:publish_busy, _owner}} ->
            File.write!(busy, run_id <> "\\n", [:append])
          other ->
            File.write!(busy, "ERROR " <> inspect(other) <> "\\n", [:append])
            System.halt(2)
        end
        """

        spawn_elixir_script(dir, script)
      end)

    try do
      assert wait_until(fn -> Enum.all?(ready_files, &File.exists?/1) end, 30_000)
      File.write!(go, "go")

      assert wait_until(
               fn ->
                 busy_count =
                   case File.read(busy) do
                     {:ok, body} -> body |> String.split("\n", trim: true) |> length()
                     {:error, _reason} -> 0
                   end

                 File.exists?(winner) and busy_count == 3
               end,
               30_000
             )

      winner_id = File.read!(winner)
      assert winner_id in run_ids

      busy_ids =
        busy
        |> File.read!()
        |> String.split("\n", trim: true)
        |> Enum.sort()

      assert busy_ids == Enum.sort(run_ids -- [winner_id])
      assert PublicationLock.owner(dir)["run_id"] == winner_id
      assert File.dir?(PublicationLock.lock_path(dir))
      assert File.exists?(stale_report)
      assert File.read!(Path.join(stale_stage, "marker")) == "stale-stage"

      File.write!(release, "go")

      for port <- ports do
        assert {0, _output} = await_port(port)
      end

      refute File.dir?(PublicationLock.lock_path(dir))
      assert PublicationLock.owner(dir) == nil
      assert {:ok, later} = PublicationLock.acquire(dir, "later_run")
      assert :ok = PublicationLock.release(later)
    after
      File.write(go, "go")
      File.write(release, "go")
      Enum.each(ports, &close_port/1)
    end
  end

  test "kernel releases publication ownership when the owner OS process is killed" do
    dir = new_project("lock_owner_death", [])
    acquired = marker_path("acquired")
    failure = marker_path("acquire_failure")

    on_exit(fn ->
      File.rm(acquired)
      File.rm(failure)
    end)

    script = """
    root = #{inspect(dir)}
    run_id = "owner_to_kill"
    case Hering.Execution.PublicationLock.acquire(root, run_id) do
      {:ok, _lock} ->
        File.write!(#{inspect(acquired)}, run_id)
        Process.sleep(:infinity)
      other ->
        File.write!(#{inspect(failure)}, inspect(other))
    end
    """

    port = spawn_elixir_script(dir, script)

    try do
      assert wait_until(fn -> File.exists?(acquired) or File.exists?(failure) end, 30_000)
      refute File.exists?(failure)
      owner = PublicationLock.owner(dir)
      assert owner["run_id"] == "owner_to_kill"
      assert is_binary(owner["os_pid"])
      assert File.dir?(PublicationLock.lock_path(dir))

      assert {:error, {:publish_busy, busy_owner}} =
               PublicationLock.acquire(dir, "parent_busy")

      assert busy_owner["run_id"] == "owner_to_kill"

      {_kill_output, 0} = System.cmd("kill", ["-KILL", owner["os_pid"]])
      {status, _output} = await_port(port)
      assert status != 0

      assert {:ok, after_death} = PublicationLock.acquire(dir, "after_owner_death")
      assert PublicationLock.owner(dir)["run_id"] == "after_owner_death"
      assert :ok = PublicationLock.release(after_death)
      refute File.dir?(PublicationLock.lock_path(dir))
    after
      close_port(port)
    end
  end

  test "publication lock handle remains owned after the acquiring Erlang task exits" do
    dir = new_project("lock_task_owner", [])

    task = Task.async(fn -> PublicationLock.acquire(dir, "task_acquired") end)
    assert {:ok, lock} = Task.await(task)
    assert {:error, {:publish_busy, owner}} = PublicationLock.acquire(dir, "contender")
    assert owner["run_id"] == "task_acquired"
    assert :ok = PublicationLock.release(lock)
    refute File.dir?(PublicationLock.lock_path(dir))
  end

  test "different project roots use independent publication locks" do
    dir_a = new_project("lock_independent_a", [])
    dir_b = new_project("lock_independent_b", [])

    assert {:ok, lock_a} = PublicationLock.acquire(dir_a, "project_a")
    assert {:ok, lock_b} = PublicationLock.acquire(dir_b, "project_b")
    assert PublicationLock.owner(dir_a)["run_id"] == "project_a"
    assert PublicationLock.owner(dir_b)["run_id"] == "project_b"
    assert :ok = PublicationLock.release(lock_a)
    assert PublicationLock.owner(dir_b)["run_id"] == "project_b"
    assert :ok = PublicationLock.release(lock_b)
    assert PublicationLock.owner(dir_a) == nil
    assert PublicationLock.owner(dir_b) == nil
  end

  test "stale and malformed publication metadata is replaced by the next controller" do
    dir =
      new_project("stale_metadata_recovery", [
        {"lib/counter.ex",
         "defmodule HeringIsoStaleMeta.Counter do\n  def value, do: :ok\nend\n"},
        {"test/counter_test.exs",
         """
         defmodule HeringIsoStaleMetaTest do
           use ExUnit.Case, async: true

           test "works" do
             assert HeringIsoStaleMeta.Counter.value() == :ok
           end
         end
         """}
      ])

    write_dead_owner_lock!(dir, "dead_owner")
    write_stale_report!(dir)
    stale_stage = Path.join([dir, "cover", ".hering-stage-dead"])
    File.mkdir_p!(stale_stage)
    File.write!(Path.join(stale_stage, "marker"), "stale")

    {first_output, first_status} = run_mix_hering(dir)
    assert first_status == 0, first_output
    read_report!(dir)
    refute File.dir?(PublicationLock.lock_path(dir))
    assert stage_dirs(dir) == []

    malformed_lock = PublicationLock.lock_path(dir)
    File.mkdir_p!(malformed_lock)
    File.write!(Path.join(malformed_lock, "owner.json"), "{not json")
    assert PublicationLock.owner(dir) == nil
    write_stale_report!(dir)

    {second_output, second_status} = run_mix_hering(dir)
    assert second_status == 0, second_output
    read_report!(dir)
    refute File.read!(report_path(dir)) == JSON.encode!(%{"stale" => true}) <> "\n"
    refute File.dir?(PublicationLock.lock_path(dir))
    assert stage_dirs(dir) == []
  end

  test "worker timeout descendant survives without corrupting a later run" do
    marker = marker_path("descendant")
    started = marker_path("descendant_started")
    release_descendant = marker_path("descendant_release")
    on_exit(fn -> Enum.each([marker, started, release_descendant], &File.rm/1) end)

    dir =
      new_project("timeout_descendant", [
        {"lib/counter.ex",
         "defmodule HeringIsoDescendant.Counter do\n  def value, do: :ok\nend\n"},
        {"test/slow_test.exs",
         """
         defmodule HeringIsoDescendantTest do
           use ExUnit.Case, async: true

           test "hangs with descendant" do
             assert HeringIsoDescendant.Counter.value() == :ok
             File.write!(#{inspect(started)}, "started")
             System.cmd("sh", [
               "-c",
               "while [ ! -f #{release_descendant} ]; do sleep 0.1; done; echo descendant >> #{marker}"
             ])
             Process.sleep(:infinity)
           end
         end
         """}
      ])

    write_stale_report!(dir)
    task = Task.async(fn -> run_mix_hering(dir, [{"HERING_WORKER_TIMEOUT_MS", "10000"}]) end)
    assert wait_until(fn -> File.exists?(started) end, 20_000)
    {timeout_output, timeout_status} = Task.await(task, 30_000)
    assert timeout_status != 0, timeout_output
    refute File.exists?(report_path(dir))
    refute File.dir?(PublicationLock.lock_path(dir))
    assert stage_dirs(dir) == []

    File.write!(
      Path.join(dir, "test/slow_test.exs"),
      """
      defmodule HeringIsoDescendantRecoveryTest do
        use ExUnit.Case, async: true

        test "recovery works" do
          assert HeringIsoDescendant.Counter.value() == :ok
        end
      end
      """
    )

    {recovery_output, recovery_status} = run_mix_hering(dir)
    assert recovery_status == 0, recovery_output

    report = read_report!(dir)
    File.write!(release_descendant, "go")
    assert wait_until(fn -> File.exists?(marker) end, 5_000)
    Process.sleep(100)
    assert read_report!(dir) == report
    assert Enum.any?(report["sites"], &(&1["kind"] == "function" and &1["hits"] > 0))
    refute File.dir?(PublicationLock.lock_path(dir))
    assert stage_dirs(dir) == []
  end

  test "orphan worker from a killed controller cannot publish into a later run" do
    {dir, ready, release} = barrier_project("orphan_live")
    port = start_mix_hering_port(dir)

    try do
      assert wait_until(fn ->
               File.exists?(ready) and File.dir?(PublicationLock.lock_path(dir)) and
                 length(stage_dirs(dir)) == 1
             end)

      old_owner = PublicationLock.owner(dir)
      old_run_id = old_owner["run_id"]
      controller_pid = old_owner["os_pid"]
      {_kill_output, 0} = System.cmd("kill", ["-KILL", controller_pid])
      {old_status, _old_output} = await_port(port)
      assert old_status != 0
      assert File.dir?(PublicationLock.lock_path(dir))

      recovery_port = start_mix_hering_port(dir)

      try do
        assert wait_until(
                 fn ->
                   owner = PublicationLock.owner(dir)

                   is_map(owner) and owner["run_id"] != old_run_id and
                     length(stage_dirs(dir)) == 1
                 end,
                 30_000
               )

        File.write!(release, "go")
        {recovery_status, recovery_output} = await_port(recovery_port)
        assert recovery_status == 0, recovery_output

        report = read_report!(dir)
        Process.sleep(300)
        assert read_report!(dir) == report
        refute File.dir?(PublicationLock.lock_path(dir))
        assert stage_dirs(dir) == []
      after
        File.write(release, "go")
        close_port(recovery_port)
      end
    after
      File.write(release, "go")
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
