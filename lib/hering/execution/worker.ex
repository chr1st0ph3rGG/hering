defmodule Hering.Execution.Worker do
  @moduledoc """
  Disposable-BEAM execution for standalone `mix hering` runs.

  The Mix task acts as a controller in the caller VM: it prepares a staging
  directory under `cover/`, removes any previous report so stale output cannot
  be mistaken for fresh evidence, runs two separate disposable BEAM processes
  with explicit `MIX_ENV=test` and identical test selection/seed/formatters,
  and promotes a combined report only when their test result sets match:

    * an unmodified Mix `test --cover` reference run whose exported OTP
      `:cover` line counters supply the line metric directly;
    * a Hering-instrumented worker run whose runtime supplies statement,
      function, branch and condition sites and hits unchanged.

  The worker owns Hering instrumentation state and the controller reads the
  reference `:cover` data; both runs bind their measurements to the same
  canonical source manifest (`files` path/SHA-256 entries), and the controller
  rejects source-manifest mismatches and completion exit status mismatches
  before publication. The combined staged report is published atomically with
  `File.rename/2` to `cover/hering.json` only after normal worker completion,
  matching completion exit status, source-manifest binding and independent
  report validation. Timeouts, worker crashes, instrumentation/compilation
  failures, missing reference data, differing test results, source-manifest
  mismatches or interrupted runs leave no newly published report (and never a
  stale previous report); identical failing test suites still publish the
  report and preserve the worker's nonzero exit status.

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
  @suite_result_env "HERING_SUITE_RESULT_PATH"
  @suite_seed_env "HERING_TEST_SEED"
  @baseline_result_env "HERING_BASELINE_RESULT_PATH"
  @reference_sources_file "reference_sources.json"
  @reference_sources_initial_file "reference_sources.initial.json"
  @reference_line_file "reference_line.json"
  @default_timeout_ms 900_000
  @default_suite_exit_status 2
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

        {build_dir, original_build_dir} = prepare_isolated_build(root, work_root, "worker")
        baseline_build_dir = original_build_dir

        baseline_name = "hering_baseline_#{run_id}"
        coverdata = Path.join([root, "cover", baseline_name <> ".coverdata"])
        baseline_result = Path.join(stage_dir, "baseline_result.json")
        worker_result = Path.join(stage_dir, "worker_result.json")
        reference_line_file = Path.join(stage_dir, @reference_line_file)
        reference_sources = Path.join(stage_dir, @reference_sources_file)
        {shared_args, seed} = shared_suite_args(args)
        suite_exit_expectation = suite_exit_expectation(args)

        controller_start =
          case PublicationLock.owner(root) do
            %{"start_time" => start} when is_binary(start) -> start
            _other -> ""
          end

        baseline_env = [
          {String.to_charlist(@stage_env), String.to_charlist(stage_dir)},
          {String.to_charlist(@controller_pid_env), String.to_charlist(System.pid())},
          {String.to_charlist(@controller_start_env), String.to_charlist(controller_start)},
          {~c"MIX_ENV", ~c"test"},
          {~c"MIX_BUILD_PATH", String.to_charlist(baseline_build_dir)},
          {String.to_charlist(@suite_result_env), String.to_charlist(baseline_result)},
          {String.to_charlist(@suite_seed_env), String.to_charlist(Integer.to_string(seed))}
        ]

        # When the reference runs in the project's normal default build tree,
        # do not leak the controller's MIX_BUILD_PATH into user tests: nested
        # `mix` commands in tests must use their own project builds. The
        # default build path resolves to baseline_build_dir anyway.
        default_build_dir = Path.join([Path.expand(root), "_build", "test"])

        baseline_env =
          if Path.expand(baseline_build_dir) == default_build_dir do
            Enum.reject(baseline_env, fn {key, _value} -> key == ~c"MIX_BUILD_PATH" end)
          else
            baseline_env
          end

        worker_env = [
          {String.to_charlist(@worker_env), ~c"1"},
          {String.to_charlist(@run_id_env), String.to_charlist(run_id)},
          {String.to_charlist(@stage_env), String.to_charlist(stage_dir)},
          {String.to_charlist(@controller_pid_env), String.to_charlist(System.pid())},
          {String.to_charlist(@controller_start_env), String.to_charlist(controller_start)},
          {String.to_charlist(@suite_result_env), String.to_charlist(worker_result)},
          {String.to_charlist(@suite_seed_env), String.to_charlist(Integer.to_string(seed))},
          {String.to_charlist(@baseline_result_env), String.to_charlist(baseline_result)},
          {~c"MIX_ENV", ~c"test"},
          {~c"MIX_BUILD_PATH", String.to_charlist(build_dir)},
          {String.to_charlist(@original_build_env), String.to_charlist(original_build_dir)}
        ]

        try do
          baseline_args =
            ["--cover", "--export-coverage", baseline_name | shared_args]

          with {:ok, baseline_status} <-
                 spawn_baseline(baseline_args, root, baseline_env),
               :ok <-
                 validate_baseline_run(
                   baseline_status,
                   baseline_result,
                   coverdata,
                   reference_sources,
                   suite_exit_expectation
                 ),
               {:ok, reference_line} <-
                 Hering.LineCoverage.Reference.evidence(
                   coverdata,
                   root,
                   baseline_build_dir
                 ),
               :ok <- write_reference_line(reference_line_file, reference_line),
               {:ok, exit_status} <-
                 spawn_worker(shared_args, root, worker_env) do
            finish_controller(
              exit_status,
              run_id,
              stage_dir,
              final_report,
              root,
              suite_exit_expectation
            )
          else
            {:timeout, elapsed_ms} ->
              IO.puts(
                :stderr,
                "Hering isolated run timed out after #{elapsed_ms}ms; no report published"
              )

              @timeout_exit_status

            {:error, {:baseline_failed, _status, {:missing_reference_source_manifest, _path}}} ->
              IO.puts(
                :stderr,
                "Hering reference source manifest is unavailable; no report published"
              )

              1

            {:error, {:baseline_failed, status, reason}} ->
              IO.puts(:stderr, "Hering isolated reference run failed: #{inspect(reason)}")
              if is_integer(status) and status > 0 and status < 256, do: status, else: 1

            {:error, reason} ->
              IO.puts(:stderr, "Hering isolated reference run failed: #{inspect(reason)}")
              1
          end
        after
          File.rm(coverdata)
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

  @doc false
  def baseline_watchdog! do
    start_controller_watchdog(
      System.get_env(@controller_pid_env),
      System.get_env(@controller_start_env),
      System.get_env(@stage_env)
    )

    :ok
  end

  @doc false
  def prepare_reference_source_manifest! do
    case System.get_env(@stage_env) do
      stage_dir when is_binary(stage_dir) ->
        path = Path.join(stage_dir, @reference_sources_initial_file)

        case Hering.MixAdapter.source_manifest() do
          {:ok, manifest} ->
            case write_manifest(path, manifest) do
              :ok ->
                :ok

              {:error, reason} ->
                Mix.raise(
                  "Hering reference source manifest could not be written: #{inspect(reason)}; no report published"
                )
            end

          {:error, reason} ->
            Mix.raise(
              "Hering reference source manifest is unavailable: #{inspect(reason)}; no report published"
            )
        end

      _other ->
        :ok
    end
  end

  @doc false
  def finish_reference_source_manifest! do
    case System.get_env(@stage_env) do
      stage_dir when is_binary(stage_dir) ->
        initial_path = Path.join(stage_dir, @reference_sources_initial_file)
        final_path = Path.join(stage_dir, @reference_sources_file)

        with {:ok, initial} <- read_manifest(initial_path),
             {:ok, current} <- Hering.MixAdapter.source_manifest() do
          if initial == current do
            File.rename!(initial_path, final_path)
            :ok
          else
            File.rm(initial_path)

            Mix.raise(
              "Hering source manifest changed during the reference run; no report published"
            )
          end
        else
          {:error, reason} ->
            Mix.raise(
              "Hering reference source manifest check failed: #{inspect(reason)}; no report published"
            )
        end

      _other ->
        :ok
    end
  end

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
        ensure_reference_source_manifest!(stage_dir, state.files)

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
        ensure_test_results_equal!(stage_dir)

        finish_result =
          try do
            {line_sites, instrumentation, line_completeness} =
              reference_line_data(stage_dir, state)

            Hering.MixAdapter.finish_project(state,
              output: stage_dir,
              announce: false,
              line_sites: line_sites,
              line_completeness: line_completeness,
              instrumentation: instrumentation
            )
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

  defp finish_controller(exit_status, run_id, stage_dir, final_report, root, expectation) do
    status = read_status(stage_dir)

    case status do
      %{"run_id" => ^run_id, "state" => "report_ready"} ->
        case validate_worker_run(exit_status, stage_dir, expectation) do
          :ok ->
            staged_report = Path.join(stage_dir, "hering.json")

            case read_valid_staged_report(staged_report) do
              {:ok, report} ->
                publish_staged_report(
                  exit_status,
                  staged_report,
                  final_report,
                  report,
                  stage_dir,
                  root
                )

              :error ->
                IO.puts(
                  :stderr,
                  "Hering worker staged report failed validation; no report published"
                )

                error_status(exit_status)
            end

          {:error, reason} ->
            IO.puts(
              :stderr,
              "Hering worker completion check failed: #{inspect(reason)}; no report published"
            )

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

  defp publish_staged_report(
         exit_status,
         staged_report,
         final_report,
         report,
         stage_dir,
         root
       ) do
    with :ok <- verify_reference_source_manifest(stage_dir, report["files"]),
         :ok <- verify_report_sources(report, root) do
      case File.rename(staged_report, final_report) do
        :ok ->
          Mix.shell().info("Hering coverage report: cover/hering.json")
          normalize_exit_status(exit_status)

        {:error, reason} ->
          IO.puts(:stderr, "Hering worker could not publish report: #{inspect(reason)}")
          error_status(exit_status)
      end
    else
      {:error, :source_manifest_mismatch} ->
        IO.puts(
          :stderr,
          "Hering reference and worker source manifests differ; no report published"
        )

        error_status(exit_status)

      {:error, {:source_manifest_unavailable, reason}} ->
        IO.puts(
          :stderr,
          "Hering reference source manifest is unavailable (#{inspect(reason)}); no report published"
        )

        error_status(exit_status)

      {:error, {:source_verification_failed, reason}} ->
        IO.puts(
          :stderr,
          "Hering source manifest verification failed (#{inspect(reason)}); no report published"
        )

        error_status(exit_status)
    end
  end

  defp verify_reference_source_manifest(stage_dir, files) do
    case read_manifest(Path.join(stage_dir, @reference_sources_file)) do
      {:ok, manifest} ->
        if manifest == files, do: :ok, else: {:error, :source_manifest_mismatch}

      {:error, reason} ->
        {:error, {:source_manifest_unavailable, reason}}
    end
  end

  defp verify_report_sources(report, root) do
    case Hering.Report.verify_sources(report, root) do
      :ok -> :ok
      {:error, reason} -> {:error, {:source_verification_failed, reason}}
    end
  end

  defp ensure_reference_source_manifest!(stage_dir, files) do
    case read_manifest(Path.join(stage_dir, @reference_sources_file)) do
      {:ok, manifest} ->
        if manifest == files do
          :ok
        else
          Mix.raise("Hering reference and worker source manifests differ; no report published")
        end

      {:error, _reason} ->
        Mix.raise("Hering reference source manifest is unavailable; no report published")
    end
  end

  defp write_manifest(path, manifest) do
    tmp = path <> ".tmp"

    try do
      File.write!(tmp, JSON.encode!(manifest) <> "\n")
      File.rename!(tmp, path)
      :ok
    rescue
      exception -> {:error, {:manifest_write_failed, Exception.message(exception)}}
    end
  end

  defp read_manifest(path) do
    case read_json_file(path) do
      manifest when is_list(manifest) -> {:ok, manifest}
      _other -> {:error, {:manifest_unavailable, path}}
    end
  end

  defp prepare_isolated_build(root, work_root, name) do
    build_dir = Path.join(work_root, name)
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

  defp read_valid_staged_report(path) do
    with true <- File.regular?(path),
         {:ok, body} <- File.read(path),
         {:ok, report} <- decode_json(body) do
      try do
        {:ok, Hering.Report.validate!(report)}
      rescue
        ArgumentError -> :error
      end
    else
      _ -> :error
    end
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

  defp spawn_baseline(args, root, env) do
    spawn_mix_process(["test" | args], "hering.baseline", args, root, env)
  end

  defp spawn_worker(args, root, env) do
    spawn_mix_process(["test" | args], "hering", args, root, env)
  end

  defp spawn_mix_process(_test_args, task, args, root, env) do
    elixir = System.find_executable("elixir") || raise "elixir executable not found in PATH"
    timeout_ms = worker_timeout_ms()

    required_file_args =
      Code.required_files()
      |> Enum.flat_map(&["-r", &1])

    mix_args =
      case task do
        "hering.baseline" ->
          ["-S", "mix", "hering.baseline" | args]

        "hering" ->
          ["-S", "mix", "hering" | args]
      end

    port =
      Port.open({:spawn_executable, elixir}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        {:args, required_file_args ++ mix_args},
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

  defp shared_suite_args(args) do
    seed =
      case find_seed(args) do
        nil -> 1_000_000 + :rand.uniform(899_999)
        value -> value
      end

    args =
      if find_seed(args) == nil do
        args ++ ["--seed", Integer.to_string(seed)]
      else
        args
      end

    formatter_args = [
      "--formatter",
      "ExUnit.CLIFormatter",
      "--formatter",
      "Hering.Execution.SuiteResultFormatter"
    ]

    {args ++ formatter_args, seed}
  end

  defp find_seed([]), do: nil
  defp find_seed(["--seed", value | _]), do: parse_seed(value)
  defp find_seed(["--seed=" <> value | _]), do: parse_seed(value)
  defp find_seed(["-s", value | _]), do: parse_seed(value)
  defp find_seed([_ | rest]), do: find_seed(rest)

  defp parse_seed(value) do
    case Integer.parse(value) do
      {seed, ""} -> seed
      _ -> raise ArgumentError, "invalid --seed value: #{inspect(value)}"
    end
  end

  defp validate_baseline_run(status, result_path, coverdata, manifest_path, expectation) do
    cond do
      not File.regular?(result_path) ->
        {:error, {:baseline_failed, status, {:missing_baseline_result, result_path}}}

      not File.regular?(coverdata) ->
        {:error, {:baseline_failed, status, {:missing_baseline_coverdata, coverdata}}}

      not File.regular?(manifest_path) ->
        {:error, {:baseline_failed, status, {:missing_reference_source_manifest, manifest_path}}}

      true ->
        case validate_suite_status(read_suite_result(result_path), status, expectation) do
          :ok -> :ok
          {:error, reason} -> {:error, {:baseline_failed, status, reason}}
        end
    end
  end

  defp validate_worker_run(exit_status, stage_dir, expectation) do
    result_path = Path.join(stage_dir, "worker_result.json")
    validate_suite_status(read_suite_result(result_path), exit_status, expectation)
  end

  defp validate_suite_status({:ok, failures}, status, expectation) do
    expected = expected_suite_statuses(failures, expectation)

    if status in expected do
      :ok
    else
      {:error, {:unexpected_exit_status, status, expected}}
    end
  end

  defp validate_suite_status(:error, _status, _expectation),
    do: {:error, :invalid_suite_result}

  defp suite_exit_expectation(args) do
    {opts, _rest, _invalid} =
      OptionParser.parse(args,
        switches: [exit_status: :integer, warnings_as_errors: :boolean]
      )

    %{
      failure_status: Keyword.get(opts, :exit_status, @default_suite_exit_status),
      warnings_as_errors?: Keyword.get(opts, :warnings_as_errors, false)
    }
  end

  defp expected_suite_statuses(failures, %{
         failure_status: failure_status,
         warnings_as_errors?: warnings_as_errors?
       }) do
    cond do
      failures > 0 and warnings_as_errors? -> [failure_status, failure_status + 1]
      failures > 0 -> [failure_status]
      warnings_as_errors? -> [0, 1]
      true -> [0]
    end
  end

  defp read_suite_result(path) do
    with {:ok, body} <- File.read(path),
         {:ok, result} <- decode_json(body),
         {:ok, failures} <- suite_failure_count(result) do
      {:ok, failures}
    else
      _ -> :error
    end
  end

  defp suite_failure_count(result) when is_map(result) do
    tests = result["tests"]
    counts = result["counts"]

    with 1 <- result["schema_version"],
         true <- is_list(tests),
         true <- is_map(counts),
         {:ok, failed} <- non_negative_count(counts["failed"]),
         {:ok, invalid} <- non_negative_count(counts["invalid"]),
         {:ok, total} <- non_negative_count(counts["tests"]),
         true <- total == length(tests),
         true <- failed == count_outcome(tests, "failed"),
         true <- invalid == count_outcome(tests, "invalid") do
      {:ok, failed + invalid}
    else
      _ -> :error
    end
  end

  defp suite_failure_count(_result), do: :error

  defp non_negative_count(value) when is_integer(value) and value >= 0, do: {:ok, value}
  defp non_negative_count(_value), do: :error

  defp count_outcome(tests, outcome) do
    Enum.count(tests, &(is_map(&1) and &1["outcome"] == outcome))
  end

  defp write_reference_line(path, reference_line) do
    tmp = path <> ".tmp"

    try do
      File.write!(tmp, JSON.encode!(reference_line) <> "\n")
      File.rename!(tmp, path)
      :ok
    rescue
      exception -> {:error, {:reference_line_write_failed, Exception.message(exception)}}
    end
  end

  defp ensure_test_results_equal!(stage_dir) do
    baseline = read_json_file(Path.join(stage_dir, "baseline_result.json"))

    worker =
      read_json_file(
        System.get_env(@suite_result_env) || Path.join(stage_dir, "worker_result.json")
      )

    cond do
      not is_map(baseline) or not is_map(worker) ->
        Mix.raise("Hering baseline and worker test results are unavailable; no report published")

      baseline != worker ->
        differing = result_differences(baseline, worker)
        suffix = if differing == [], do: "", else: " (#{Enum.join(differing, ", ")})"
        Mix.raise("Hering baseline and worker test results differ#{suffix}; no report published")

      true ->
        :ok
    end
  end

  defp result_differences(baseline, worker) do
    base_tests = Map.new(Map.get(baseline, "tests", []), &{&1["id"], &1["outcome"]})
    worker_tests = Map.new(Map.get(worker, "tests", []), &{&1["id"], &1["outcome"]})

    ids =
      (Map.keys(base_tests) ++ Map.keys(worker_tests))
      |> Enum.uniq()
      |> Enum.sort()

    ids
    |> Enum.filter(fn id -> Map.get(base_tests, id) != Map.get(worker_tests, id) end)
    |> Enum.take(5)
    |> Enum.map(fn id -> "#{id}: #{base_tests[id]} vs #{worker_tests[id]}" end)
    |> then(fn details ->
      if map_size(base_tests) != map_size(worker_tests) or length(ids) > 5,
        do: details ++ ["#{length(ids)} differing ids total"],
        else: details
    end)
  end

  defp reference_line_data(stage_dir, state) do
    files = state.files
    manifest_modules = Map.get(state, :manifest_modules, %{})

    case read_json_file(Path.join(stage_dir, @reference_line_file)) do
      %{"sites" => line_sites, "modules" => reference_modules}
      when is_list(line_sites) and is_map(reference_modules) ->
        case Hering.LineCoverage.Reference.validate_manifest(
               files,
               manifest_modules,
               reference_modules
             ) do
          :ok ->
            # The canonical report source manifest is the project's Elixir
            # source scope. A baseline Mix :cover run may also instrument
            # Erlang modules in `src/`; those are outside Hering's declared
            # report scope and are not silently added to the manifest. Line
            # sites for every report file are the original :cover counters
            # unchanged.
            allowed = MapSet.new(Enum.map(files, & &1["path"]))
            scoped_sites = Enum.filter(line_sites, &MapSet.member?(allowed, &1["file"]))

            {scoped_sites, Hering.Report.instrumentation_identity(:separate_cover_reference),
             "complete"}

          {:error, reason} ->
            Mix.raise(
              "Hering reference line evidence does not account for the report manifest: #{inspect(reason)}; no report published"
            )
        end

      _other ->
        Mix.raise("Hering reference line evidence is unavailable; no report published")
    end
  end

  defp read_json_file(path) do
    with {:ok, body} <- File.read(path) do
      try do
        JSON.decode!(body)
      rescue
        _ -> nil
      end
    else
      _ -> nil
    end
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
