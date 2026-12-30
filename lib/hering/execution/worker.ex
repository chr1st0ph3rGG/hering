defmodule Hering.Execution.Worker do
  @moduledoc """
  Disposable-BEAM execution for standalone `mix hering` runs.

  The Mix task acts as a controller in the caller VM: it prepares a staging
  directory under `cover/`, removes any previous report so stale output cannot
  be mistaken for fresh evidence, and starts one disposable BEAM process
  (`elixir -S mix hering ...`) with explicit `MIX_ENV=test` and worker
  environment markers. The worker owns instrumentation state and runs the test
  suite; the controller only receives the exit status and staged artifacts.

  Output publication is atomic: the worker builds and validates the canonical
  report in the staging directory, writes a status file containing the unique
  run id, and the controller promotes the report with a single `File.rename/2`
  to `cover/hering.json` only after normal worker completion and independent
  report validation. Timeouts, worker crashes, instrumentation/compilation
  failures or interrupted runs leave no newly published report (and never a
  stale previous report); failing test suites still publish the report and
  preserve the worker's nonzero exit status.

  A bounded timeout can be configured with `HERING_WORKER_TIMEOUT_MS`
  (default: `#{900_000}` ms). The worker path refuses to recurse into another
  controller: the controller marker is removed before tests run.
  """

  alias Hering.Execution.PublicationLock

  @worker_env "HERING_WORKER"
  @run_id_env "HERING_WORKER_RUN_ID"
  @stage_env "HERING_WORKER_STAGE_DIR"
  @timeout_env "HERING_WORKER_TIMEOUT_MS"
  @original_build_env "HERING_WORKER_ORIGINAL_BUILD_PATH"
  @controller_pid_env "HERING_WORKER_CONTROLLER_PID"
  @controller_start_env "HERING_WORKER_CONTROLLER_START"
  @default_timeout_ms 900_000
  @timeout_exit_status 124
  @conflict_exit_status 75

  @spec run_controller([String.t()]) :: non_neg_integer()
  def run_controller(args) when is_list(args) do
    root = File.cwd!()
    run_id = new_run_id()

    case PublicationLock.acquire(root, run_id) do
      {:ok, lock} ->
        try do
          run_owned_controller(root, run_id, args)
        after
          PublicationLock.release(lock)
        end

      {:error, {:publish_busy, owner}} ->
        IO.puts(
          :stderr,
          "Hering publication target cover/hering.json is busy: owned by #{format_owner(owner)}"
        )

        @conflict_exit_status

      {:error, reason} ->
        IO.puts(:stderr, "Hering could not acquire publication lock: #{inspect(reason)}")
        1
    end
  end

  defp run_owned_controller(root, run_id, args) do
    cover_dir = Path.join(root, "cover")
    final_report = Path.join(cover_dir, "hering.json")
    stage_dir = Path.join(cover_dir, ".hering-stage-#{run_id}")

    cleanup_stale_stages(cover_dir)

    case remove_stale_report(final_report) do
      :ok ->
        File.mkdir_p!(stage_dir)
        work_root = Path.join(System.tmp_dir!(), "hering-worker-#{run_id}")
        {build_dir, original_build_dir} = prepare_isolated_build(root, work_root)

        controller_start =
          case PublicationLock.owner(root) do
            %{"start_time" => start} when is_binary(start) -> start
            _other -> ""
          end

        env = [
          {String.to_charlist(@worker_env), ~c"1"},
          {String.to_charlist(@run_id_env), String.to_charlist(run_id)},
          {String.to_charlist(@stage_env), String.to_charlist(stage_dir)},
          {String.to_charlist(@controller_pid_env), String.to_charlist(System.pid())},
          {String.to_charlist(@controller_start_env), String.to_charlist(controller_start)},
          {~c"MIX_ENV", ~c"test"},
          {~c"MIX_BUILD_PATH", String.to_charlist(build_dir)},
          {String.to_charlist(@original_build_env), String.to_charlist(original_build_dir)}
        ]

        try do
          case spawn_worker(args, root, env) do
            {:ok, exit_status} ->
              finish_controller(exit_status, run_id, stage_dir, final_report)

            {:timeout, elapsed_ms} ->
              IO.puts(
                :stderr,
                "Hering worker timed out after #{elapsed_ms}ms; no report published"
              )

              @timeout_exit_status
          end
        after
          File.rm_rf(stage_dir)
          cleanup_stale_stages(cover_dir)
          File.rm_rf(work_root)
        end

      {:error, reason} ->
        IO.puts(
          :stderr,
          "Hering could not remove stale report cover/hering.json: #{inspect(reason)}"
        )

        1
    end
  end

  defp remove_stale_report(path) do
    case File.rm(path) do
      :ok -> :ok
      {:error, :enoent} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp cleanup_stale_stages(cover_dir) do
    cover_dir
    |> Path.join(".hering-stage-*")
    |> Path.wildcard(match_dot: true)
    |> Enum.each(&File.rm_rf/1)

    :ok
  end

  defp format_owner(owner) when is_map(owner) do
    "pid #{owner["os_pid"] || "unknown"}, run #{owner["run_id"] || "unknown"}"
  end

  defp format_owner(other), do: inspect(other)

  @doc """
  Runs inside the disposable worker BEAM.
  """
  @spec run_worker([String.t()]) :: :ok
  def run_worker(args) when is_list(args) do
    run_id = System.get_env(@run_id_env)
    stage_dir = System.get_env(@stage_env)
    controller_pid = System.get_env(@controller_pid_env)
    controller_start = System.get_env(@controller_start_env)

    # Remove controller markers before user tests run so a nested invocation is
    # not mistaken for this worker mode.
    System.delete_env(@worker_env)
    System.delete_env(@run_id_env)
    System.delete_env(@stage_env)
    System.delete_env(@controller_pid_env)
    System.delete_env(@controller_start_env)

    if not (is_binary(run_id) and is_binary(stage_dir)) do
      Mix.raise("Hering worker requires controller stage environment")
    end

    start_controller_watchdog(controller_pid, controller_start, stage_dir)
    File.mkdir_p!(stage_dir)

    try do
      execute_worker(args, run_id, stage_dir, controller_pid, controller_start)
    rescue
      exception ->
        write_status(stage_dir, %{
          "run_id" => run_id,
          "state" => "error",
          "error" => Exception.message(exception)
        })

        reraise exception, __STACKTRACE__
    catch
      kind, reason ->
        write_status(stage_dir, %{
          "run_id" => run_id,
          "state" => "error",
          "error" => "#{kind}: #{inspect(reason)}"
        })

        :erlang.raise(kind, reason, __STACKTRACE__)
    end
  end

  defp execute_worker(args, run_id, stage_dir, controller_pid, controller_start) do
    compile_dir = compile_mirror_dir(run_id)

    case Hering.MixAdapter.instrument_worker_project(compile_dir: compile_dir) do
      {:ok, state} ->
        # The worker itself already loaded the project with its isolated build
        # path. Do not leak that controller-internal variable into user test
        # processes or nested Mix commands.
        System.delete_env("MIX_BUILD_PATH")
        System.delete_env(@original_build_env)

        test_outcome =
          try do
            Mix.Task.run("test", ["--no-compile" | args])
            :ok
          rescue
            exception -> {:error, Exception.message(exception)}
          catch
            kind, reason -> {:error, "#{kind}: #{inspect(reason)}"}
          end

        ensure_controller_alive!(controller_pid, controller_start, stage_dir)

        finish_result =
          try do
            Hering.MixAdapter.finish_project(state, output: stage_dir, announce: false)
          rescue
            exception -> {:error, {:report_exception, Exception.message(exception)}}
          catch
            kind, reason -> {:error, {:report_exit, kind, reason}}
          end

        ensure_controller_alive!(controller_pid, controller_start, stage_dir)

        case {test_outcome, finish_result} do
          {:ok, {:ok, _report, _path}} ->
            write_status(stage_dir, %{"run_id" => run_id, "state" => "report_ready"})
            :ok

          {:ok, {:error, reason}} ->
            write_status(stage_dir, %{
              "run_id" => run_id,
              "state" => "error",
              "error" => "report failed: #{inspect(reason)}"
            })

            Mix.raise("Hering worker report failed: #{inspect(reason)}")

          {error, _finish} ->
            write_status(stage_dir, %{
              "run_id" => run_id,
              "state" => "error",
              "error" => "test task failed: #{inspect(error)}"
            })

            Mix.raise("Hering worker test execution failed: #{inspect(error)}")
        end

      {:error, reason} ->
        write_status(stage_dir, %{
          "run_id" => run_id,
          "state" => "error",
          "error" => "instrumentation failed: #{inspect(reason)}"
        })

        Mix.raise("Hering worker instrumentation failed: #{inspect(reason)}")
    end
  end

  defp compile_mirror_dir(run_id) do
    case System.get_env("MIX_BUILD_PATH") do
      build_path when is_binary(build_path) and build_path != "" ->
        Path.join(Path.dirname(build_path), "compile")

      _ ->
        Path.join(System.tmp_dir!(), "hering_compile_#{run_id}")
    end
  end

  defp finish_controller(exit_status, run_id, stage_dir, final_report) do
    status = read_status(stage_dir)

    case status do
      %{"run_id" => ^run_id, "state" => "report_ready"} ->
        staged_report = Path.join(stage_dir, "hering.json")

        if valid_staged_report?(staged_report) do
          case File.rename(staged_report, final_report) do
            :ok ->
              Mix.shell().info("Hering coverage report: cover/hering.json")
              normalize_exit_status(exit_status)

            {:error, reason} ->
              IO.puts(:stderr, "Hering worker could not publish report: #{inspect(reason)}")
              error_status(exit_status)
          end
        else
          IO.puts(:stderr, "Hering worker staged report failed validation; no report published")
          error_status(exit_status)
        end

      %{"run_id" => ^run_id, "state" => "error", "error" => error} ->
        IO.puts(:stderr, "Hering worker failed: #{error}")
        error_status(exit_status)

      _missing_or_mismatched ->
        IO.puts(
          :stderr,
          "Hering worker exited without a valid staged result (status #{exit_status}); no report published"
        )

        error_status(exit_status)
    end
  end

  defp prepare_isolated_build(root, work_root) do
    build_dir = Path.join(work_root, "build")
    File.rm_rf!(work_root)
    File.mkdir_p!(build_dir)

    source_build =
      case System.get_env("MIX_BUILD_PATH") do
        path when is_binary(path) and path != "" -> Path.expand(path, root)
        _ -> Path.join([root, "_build", "test"])
      end

    if File.dir?(source_build) do
      copy_contents!(source_build, build_dir)
    end

    {build_dir, source_build}
  end

  defp copy_contents!(source, destination) do
    source
    |> File.ls!()
    |> Enum.each(fn entry ->
      File.cp_r!(Path.join(source, entry), Path.join(destination, entry))
    end)
  end

  defp read_status(stage_dir) do
    case File.read(Path.join(stage_dir, "status.json")) do
      {:ok, body} ->
        try do
          JSON.decode!(body)
        rescue
          _ -> nil
        end

      {:error, _reason} ->
        nil
    end
  end

  defp valid_staged_report?(path) do
    with true <- File.regular?(path),
         {:ok, body} <- File.read(path),
         {:ok, report} <- decode_json(body) do
      _canonical = Hering.Report.validate!(report)
      true
    else
      _ -> false
    end
  rescue
    ArgumentError -> false
  end

  defp decode_json(body) do
    {:ok, JSON.decode!(body)}
  rescue
    _ -> :error
  end

  defp normalize_exit_status(0), do: 0
  defp normalize_exit_status(status) when is_integer(status) and status > 0, do: status
  defp normalize_exit_status(_status), do: 1

  defp error_status(0), do: 1
  defp error_status(status) when is_integer(status) and status > 0, do: status
  defp error_status(_status), do: 1

  defp write_status(stage_dir, status) do
    path = Path.join(stage_dir, "status.json")
    tmp = path <> ".tmp.#{System.pid()}"

    try do
      File.write!(tmp, JSON.encode!(status) <> "\n")
      File.rename!(tmp, path)
      :ok
    rescue
      _ -> :ok
    end
  end

  defp spawn_worker(args, root, env) do
    elixir = System.find_executable("elixir") || raise "elixir executable not found in PATH"
    timeout_ms = worker_timeout_ms()

    required_file_args =
      Code.required_files()
      |> Enum.flat_map(&["-r", &1])

    port =
      Port.open({:spawn_executable, elixir}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        {:args, required_file_args ++ ["-S", "mix", "hering" | args]},
        {:cd, root},
        {:env, env}
      ])

    os_pid =
      case Port.info(port, :os_pid) do
        {:os_pid, pid} -> pid
        _ -> nil
      end

    wait_for_port(port, os_pid, System.monotonic_time(:millisecond) + timeout_ms, timeout_ms)
  end

  defp wait_for_port(port, os_pid, deadline, timeout_ms) do
    remaining = deadline - System.monotonic_time(:millisecond)

    if remaining <= 0 do
      timeout_worker(port, os_pid, timeout_ms)
    else
      receive do
        {^port, {:data, data}} ->
          IO.binwrite(:stdio, data)
          wait_for_port(port, os_pid, deadline, timeout_ms)

        {^port, {:exit_status, status}} ->
          close_port_safely(port)
          {:ok, status}
      after
        remaining ->
          timeout_worker(port, os_pid, timeout_ms)
      end
    end
  end

  defp timeout_worker(port, os_pid, timeout_ms) do
    kill_os_process(os_pid)
    close_port_safely(port)
    {:timeout, timeout_ms}
  end

  defp kill_os_process(nil), do: :ok

  defp kill_os_process(os_pid) when is_integer(os_pid) do
    _ =
      System.cmd("kill", ["-KILL", Integer.to_string(os_pid)], stderr_to_stdout: true)

    :ok
  rescue
    _ -> :ok
  end

  defp close_port_safely(port) do
    Port.close(port)
    :ok
  catch
    :error, _ -> :ok
  end

  defp worker_timeout_ms do
    case System.get_env(@timeout_env) do
      nil ->
        @default_timeout_ms

      value ->
        case Integer.parse(value) do
          {timeout, ""} when timeout > 0 -> timeout
          _ -> raise ArgumentError, "invalid #{@timeout_env}: #{inspect(value)}"
        end
    end
  end

  defp start_controller_watchdog(nil, _controller_start, _stage_dir), do: :ok

  defp start_controller_watchdog(controller_pid, controller_start, stage_dir)
       when is_binary(controller_pid) do
    case Integer.parse(String.trim(controller_pid)) do
      {_pid, ""} ->
        spawn(fn -> watch_controller(controller_pid, controller_start, stage_dir) end)
        :ok

      _ ->
        :ok
    end
  end

  defp watch_controller(controller_pid, controller_start, stage_dir) do
    Process.sleep(200)

    if PublicationLock.process_alive?(controller_pid, controller_start) do
      watch_controller(controller_pid, controller_start, stage_dir)
    else
      File.rm_rf(stage_dir)
      System.halt(1)
    end
  end

  defp ensure_controller_alive!(controller_pid, controller_start, stage_dir)
       when is_binary(controller_pid) and controller_pid != "" do
    if not PublicationLock.process_alive?(controller_pid, controller_start) do
      File.rm_rf(stage_dir)
      System.halt(1)
    end
  end

  defp ensure_controller_alive!(_controller_pid, _controller_start, _stage_dir), do: :ok

  defp new_run_id do
    "run_" <>
      Integer.to_string(System.unique_integer([:positive, :monotonic])) <>
      "_" <> Base.url_encode64(:crypto.strong_rand_bytes(8), padding: false)
  end
end
