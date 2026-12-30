# Bounded local runtime benchmark (WP34).
#
# Measures only Hering.Runtime/Runtime.Registry overhead directly; it does not
# start Mix instrumentation/workers or any ecosystem project. Run from the repo:
#
#   mix run --no-compile benchmarks/runtime/measure.exs -- --trials 5 --out FILE
#
# All string keys are JSON-friendly; raw per-trial measurements and summaries
# (median/min/max/p95/spread) are preserved. No performance threshold is
# enforced; this is a baseline/regression observation harness only.

defmodule Hering.RuntimeBench do
  alias Hering.Runtime

  @writer_count_key :"$hering_writers_active"
  @closing_key :"$hering_closing"
  @scenarios ~w(
    one_writer
    twenty_writers
    long_lived_writer_1000_runs
    registry_single_lifecycle
    registry_contention
    suspended_writer_finalization
    killed_writer_finalization
  )

  def main(argv) do
    Application.ensure_all_started(:crypto)

    argv =
      case argv do
        ["--" | rest] -> rest
        other -> other
      end

    {opts, rest, invalid} =
      OptionParser.parse(argv, strict: [trials: :integer, out: :string, scenario: :string])

    if invalid != [] or rest != [] do
      raise ArgumentError, "invalid benchmark arguments: #{inspect(invalid ++ rest)}"
    end

    trials = Keyword.get(opts, :trials, 5)

    unless is_integer(trials) and trials > 0 do
      raise ArgumentError, "trials must be a positive integer"
    end

    scenarios =
      case Keyword.get(opts, :scenario) do
        nil -> @scenarios
        name -> [name]
      end

    unknown = scenarios -- @scenarios

    if unknown != [] do
      raise ArgumentError, "unknown scenarios: #{inspect(unknown)}"
    end

    results =
      Map.new(scenarios, fn scenario ->
        {scenario, run_trials(scenario, trials)}
      end)

    payload = %{
      "schema_version" => 1,
      "generated_at_utc" => DateTime.utc_now() |> DateTime.to_iso8601(),
      "runtime" => %{
        "elixir" => System.version(),
        "otp" => to_string(System.otp_release()),
        "erts" => to_string(:erlang.system_info(:version)),
        "architecture" => to_string(:erlang.system_info(:system_architecture))
      },
      "trials" => trials,
      "scope" => "direct Hering.Runtime/Runtime.Registry API; excludes Mix/worker/ecosystem overhead",
      "scenarios" => results
    }

    encoded = JSON.encode!(payload) <> "\n"

    case Keyword.get(opts, :out) do
      nil ->
        IO.puts(encoded)

      path ->
        File.mkdir_p!(Path.dirname(path))
        File.write!(path, encoded)
        IO.puts("RUNTIME_BENCH_OUT=#{path}")
        IO.puts("RUNTIME_BENCH_SCENARIOS=#{Enum.join(scenarios, ",")}")
    end
  end

  defp run_trials(scenario, trials) do
    raw =
      for trial <- 1..trials do
        result = run_isolated(fn -> execute(scenario) end)
        Map.put(result, "trial", trial)
      end

    %{
      "scenario" => scenario,
      "raw_trials" => raw,
      "summary" => summarize(raw)
    }
  end

  defp run_isolated(fun) do
    parent = self()
    ref = make_ref()

    pid =
      spawn(fn ->
        result =
          try do
            fun.()
          rescue
            exception -> %{"error" => Exception.format(:error, exception, __STACKTRACE__)}
          catch
            kind, reason -> %{"error" => "#{kind}: #{inspect(reason)}"}
          end

        send(parent, {ref, result})
      end)

    receive do
      {^ref, result} ->
        result
    after
      60_000 ->
        Process.exit(pid, :kill)
        %{"error" => "scenario timeout"}
    end
  end

  defp execute("one_writer"), do: one_writer_trial()
  defp execute("twenty_writers"), do: twenty_writers_trial()
  defp execute("long_lived_writer_1000_runs"), do: long_lived_trial()
  defp execute("registry_single_lifecycle"), do: registry_single_lifecycle_trial()
  defp execute("registry_contention"), do: registry_contention_trial()
  defp execute("suspended_writer_finalization"), do: suspended_writer_trial()
  defp execute("killed_writer_finalization"), do: killed_writer_trial()

  defp one_writer_trial do
    warm_registry!()
    env_before = env_snapshot()
    hits = 100_000
    {:ok, run} = Runtime.start(["hot", "cold"])
    active_env = env_snapshot()

    t0 = mono_ns()
    Enum.each(1..hits, fn _ -> :ok = Runtime.hit(run, "hot") end)
    hit_elapsed = mono_ns() - t0

    exact_snapshot? = Runtime.snapshot(run) == %{"hot" => hits, "cold" => 0}

    close_t0 = mono_ns()
    {:ok, counts} = Runtime.close(run)
    close_elapsed = mono_ns() - close_t0
    _ = counts

    env_after = env_snapshot()

    base_env_metrics(env_before, active_env, env_after)
    |> Map.merge(%{
      "hits" => hits,
      "hit_elapsed_ns" => hit_elapsed,
      "hits_per_second" => hits * 1_000_000_000 / max(hit_elapsed, 1),
      "close_elapsed_ns" => close_elapsed,
      "exact_hits" => exact_snapshot?,
      "closed_exact" => counts == %{"hot" => hits, "cold" => 0}
    })
  end

  defp twenty_writers_trial do
    warm_registry!()
    env_before = env_snapshot()
    writers = 20
    per_writer = 1_000
    {:ok, run} = Runtime.start(["hot", "cold"])
    active_env = env_snapshot()

    t0 = mono_ns()

    tasks =
      for _ <- 1..writers do
        Task.async(fn ->
          Enum.each(1..per_writer, fn _ -> :ok = Runtime.hit(run, "hot") end)
          length(Process.get())
        end)
      end

    writer_pd = Enum.map(tasks, &Task.await(&1, 30_000))
    hit_elapsed = mono_ns() - t0
    exact_total = writers * per_writer

    exact_snapshot? = Runtime.snapshot(run) == %{"hot" => exact_total, "cold" => 0}

    close_t0 = mono_ns()
    {:ok, counts} = Runtime.close(run)
    close_elapsed = mono_ns() - close_t0
    env_after = env_snapshot()

    base_env_metrics(env_before, active_env, env_after)
    |> Map.merge(%{
      "writers" => writers,
      "hits_per_writer" => per_writer,
      "total_hits" => exact_total,
      "hit_elapsed_ns" => hit_elapsed,
      "hits_per_second" => exact_total * 1_000_000_000 / max(hit_elapsed, 1),
      "writer_pd_entries_min" => Enum.min(writer_pd),
      "writer_pd_entries_max" => Enum.max(writer_pd),
      "close_elapsed_ns" => close_elapsed,
      "exact_hits" => exact_snapshot?,
      "closed_exact" => counts == %{"hot" => exact_total, "cold" => 0}
    })
  end

  defp long_lived_trial do
    warm_registry!()
    env_before = env_snapshot()
    runs = 1_000
    seed = System.unique_integer([:positive])

    t0 = mono_ns()

    Enum.each(1..runs, fn iteration ->
      token = "bench-ll-#{seed}-#{iteration}"
      {:ok, run} = Runtime.start(["site"], token: token)
      :ok = Runtime.record(token, "site")
      {:ok, %{"site" => 1}} = Runtime.close(run)
    end)

    elapsed = mono_ns() - t0
    env_after = env_snapshot()

    base_env_metrics(env_before, nil, env_after)
    |> Map.merge(%{
      "runs" => runs,
      "elapsed_ns" => elapsed,
      "runs_per_second" => runs * 1_000_000_000 / max(elapsed, 1)
    })
  end

  defp registry_single_lifecycle_trial do
    warm_registry!()
    env_before = env_snapshot()
    iterations = 100
    seed = System.unique_integer([:positive])

    start_latencies =
      for iteration <- 1..iterations do
        token = "bench-single-#{seed}-#{iteration}"
        t0 = mono_ns()
        {:ok, run} = Runtime.start(["site"], token: token)
        start_ns = mono_ns() - t0
        :ok = Runtime.hit(run, "site")
        t_close = mono_ns()
        {:ok, %{"site" => 1}} = Runtime.close(run)
        close_ns = mono_ns() - t_close
        {start_ns, close_ns}
      end

    starts = Enum.map(start_latencies, &elem(&1, 0))
    closes = Enum.map(start_latencies, &elem(&1, 1))
    env_after = env_snapshot()

    base_env_metrics(env_before, nil, env_after)
    |> Map.merge(latency_metrics("start", starts))
    |> Map.merge(latency_metrics("close", closes))
    |> Map.put("lifecycles", iterations)
  end

  defp registry_contention_trial do
    warm_registry!()
    env_before = env_snapshot()
    workers = 20
    hits_per_run = 100
    seed = System.unique_integer([:positive])

    t0 = mono_ns()

    tasks =
      for worker <- 1..workers do
        Task.async(fn ->
          token = "bench-contend-#{seed}-#{worker}"
          t_start = mono_ns()
          {:ok, run} = Runtime.start(["site"], token: token)
          start_ns = mono_ns() - t_start

          Enum.each(1..hits_per_run, fn _ -> :ok = Runtime.hit(run, "site") end)

          t_close = mono_ns()
          {:ok, %{"site" => count}} = Runtime.close(run)
          true = count == hits_per_run
          close_ns = mono_ns() - t_close
          {start_ns, close_ns}
        end)
      end

    pairs = Enum.map(tasks, &Task.await(&1, 30_000))
    elapsed = mono_ns() - t0
    starts = Enum.map(pairs, &elem(&1, 0))
    closes = Enum.map(pairs, &elem(&1, 1))
    env_after = env_snapshot()

    base_env_metrics(env_before, nil, env_after)
    |> Map.merge(latency_metrics("start", starts))
    |> Map.merge(latency_metrics("close", closes))
    |> Map.merge(%{
      "workers" => workers,
      "hits_per_run" => hits_per_run,
      "wall_elapsed_ns" => elapsed,
      "runs_per_second" => workers * 1_000_000_000 / max(elapsed, 1),
      "exact_closes" => length(pairs)
    })
  end

  defp suspended_writer_trial do
    warm_registry!()
    env_before = env_snapshot()
    {:ok, run} = Runtime.start(["hot", "cold"])
    writer = spawn_inflight_writer(run)
    inflight = suspend_writer_in_flight(writer, run)

    finalizer =
      Task.async(fn ->
        t0 = mono_ns()
        result = Runtime.finalize(run)
        {result, mono_ns() - t0}
      end)

    wait_for_closing_or_deleted(run.table, 5_000)

    unrelated_t0 = mono_ns()
    {:ok, other} = Runtime.start(["other"], token: "bench-unrelated-#{System.unique_integer([:positive])}")
    unrelated_start_ns = mono_ns() - unrelated_t0
    unrelated_value = Runtime.snapshot(other)["other"]
    :ok = Runtime.stop(other)

    {finalize_result, finalize_ns} = Task.await(finalizer, 30_000)
    stop_writer(writer)
    env_after = env_snapshot()

    base_env_metrics(env_before, nil, env_after)
    |> Map.merge(%{
      "inflight_writer_count" => inflight,
      "finalize_elapsed_ns" => finalize_ns,
      "unrelated_start_elapsed_ns" => unrelated_start_ns,
      "unrelated_start_value" => unrelated_value,
      "finalize_result" => inspect(finalize_result)
    })
  end

  defp killed_writer_trial do
    warm_registry!()
    env_before = env_snapshot()
    {:ok, run} = Runtime.start(["hot", "cold"])
    writer = spawn_inflight_writer(run)
    inflight = suspend_writer_in_flight(writer, run)
    monitor = Process.monitor(writer)
    Process.exit(writer, :kill)

    receive do
      {:DOWN, ^monitor, :process, ^writer, _reason} -> :ok
    after
      5_000 -> raise "killed writer did not terminate"
    end

    t0 = mono_ns()
    finalize_result = Runtime.finalize(run)
    finalize_ns = mono_ns() - t0
    env_after = env_snapshot()

    base_env_metrics(env_before, nil, env_after)
    |> Map.merge(%{
      "inflight_writer_count" => inflight,
      "finalize_elapsed_ns" => finalize_ns,
      "finalize_result" => inspect(finalize_result)
    })
  end

  defp warm_registry! do
    token = "bench-warm-#{System.unique_integer([:positive])}"
    {:ok, run} = Runtime.start(["warm"], token: token)
    :ok = Runtime.stop(run)
    :ok
  end

  defp env_snapshot do
    :erlang.garbage_collect()
    registry = Process.whereis(Hering.Runtime.Registry)

    {ets_tables, registry_tables} =
      case :ets.all() do
        tables ->
          registry_count =
            if is_pid(registry) do
              Enum.count(tables, fn table ->
                case :ets.info(table, :owner) do
                  ^registry -> true
                  _other -> false
                end
              end)
            else
              0
            end

          {length(tables), registry_count}
      end

    %{
      "pd_entries" => length(Process.get()),
      "ets_tables" => ets_tables,
      "registry_owned_tables" => registry_tables,
      "memory_total_bytes" => :erlang.memory(:total),
      "process_memory_bytes" =>
        case Process.info(self(), :memory) do
          {:memory, bytes} -> bytes
          _other -> 0
        end
    }
  end

  defp base_env_metrics(env_before, active, env_after) do
    %{
      "pd_entries_before" => env_before["pd_entries"],
      "pd_entries_active" => if(active, do: active["pd_entries"], else: nil),
      "pd_entries_after" => env_after["pd_entries"],
      "pd_entries_delta" => env_after["pd_entries"] - env_before["pd_entries"],
      "ets_tables_before" => env_before["ets_tables"],
      "ets_tables_active" => if(active, do: active["ets_tables"], else: nil),
      "ets_tables_after" => env_after["ets_tables"],
      "ets_retained_tables" => env_after["ets_tables"] - env_before["ets_tables"],
      "registry_owned_tables_before" => env_before["registry_owned_tables"],
      "registry_owned_tables_active" => if(active, do: active["registry_owned_tables"], else: nil),
      "registry_owned_tables_after" => env_after["registry_owned_tables"],
      "registry_owned_tables_retained" =>
        env_after["registry_owned_tables"] - env_before["registry_owned_tables"],
      "memory_total_before_bytes" => env_before["memory_total_bytes"],
      "memory_total_after_bytes" => env_after["memory_total_bytes"],
      "memory_total_delta_bytes" => env_after["memory_total_bytes"] - env_before["memory_total_bytes"],
      "process_memory_before_bytes" => env_before["process_memory_bytes"],
      "process_memory_after_bytes" => env_after["process_memory_bytes"]
    }
  end

  defp spawn_inflight_writer(run) do
    writer =
      spawn(fn ->
        receive do
          :go -> :ok
        end

        loop = fn loop ->
          try do
            _ = Runtime.hit(run, "hot")
          rescue
            _exception -> :ok
          catch
            _kind, _reason -> :ok
          end

          receive do
            :stop -> :ok
          after
            0 -> loop.(loop)
          end
        end

        loop.(loop)
      end)

    send(writer, :go)
    writer
  end

  defp suspend_writer_in_flight(writer, run, attempts \\ 5_000) do
    cond do
      attempts <= 0 ->
        raise "could not suspend writer inside an admitted hit"

      not Process.alive?(writer) ->
        raise "writer exited before suspension"

      true ->
        :erlang.suspend_process(writer)

        count =
          case :ets.lookup(run.table, @writer_count_key) do
            [{@writer_count_key, value}] when is_integer(value) and value > 0 -> value
            _other -> 0
          end

        if count > 0 do
          count
        else
          :erlang.resume_process(writer)
          :erlang.yield()
          suspend_writer_in_flight(writer, run, attempts - 1)
        end
    end
  end

  defp wait_for_closing_or_deleted(_table, attempts) when attempts <= 0 do
    raise "finalizer did not claim the run"
  end

  defp wait_for_closing_or_deleted(table, attempts) do
    case :ets.info(table) do
      :undefined ->
        :ok

      _info ->
        case :ets.lookup(table, @closing_key) do
          [{@closing_key, true}] ->
            :ok

          _other ->
            :erlang.yield()
            wait_for_closing_or_deleted(table, attempts - 1)
        end
    end
  rescue
    ArgumentError -> :ok
  end

  defp stop_writer(writer) do
    if Process.alive?(writer) do
      Process.exit(writer, :kill)
    end

    :ok
  end

  defp latency_metrics(prefix, values) do
    sorted = Enum.sort(values)
    count = length(sorted)

    %{
      "#{prefix}_min_ns" => List.first(sorted),
      "#{prefix}_median_ns" => percentile(sorted, 0.5),
      "#{prefix}_p95_ns" => percentile(sorted, 0.95),
      "#{prefix}_max_ns" => List.last(sorted),
      "#{prefix}_count" => count
    }
  end

  defp mono_ns, do: System.monotonic_time(:nanosecond)

  defp summarize(raw_trials) do
    raw_trials
    |> Enum.flat_map(&Map.keys/1)
    |> Enum.reject(&(&1 in ["error", "trial"]))
    |> Enum.uniq()
    |> Enum.sort()
    |> Map.new(fn key ->
      values =
        raw_trials
        |> Enum.map(&Map.get(&1, key))
        |> Enum.filter(&is_number/1)

      if values == [] or length(values) != length(raw_trials) do
        {key, nil}
      else
        sorted = Enum.sort(values)

        {key,
         %{
           "min" => List.first(sorted),
           "median" => percentile(sorted, 0.5),
           "p95" => percentile(sorted, 0.95),
           "max" => List.last(sorted),
           "spread" => List.last(sorted) - List.first(sorted)
         }}
      end
    end)
  end

  defp percentile(sorted, fraction) when sorted != [] do
    rank = trunc(:math.ceil(length(sorted) * fraction))
    index = max(min(rank, length(sorted)) - 1, 0)
    Enum.at(sorted, index)
  end
end

Hering.RuntimeBench.main(System.argv())
