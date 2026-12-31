defmodule Hering.RuntimeTest do
  use ExUnit.Case, async: false

  alias Hering.{Instrumenter, Runtime}

  test "finalization waiting for a suspended in-flight writer does not block unrelated registry starts" do
    token = "nonblocking-finalize-#{System.unique_integer([:positive])}"
    {:ok, run} = Runtime.start(["hot"], token: token)
    writer = spawn_inflight_writer(run)
    inflight = suspend_writer_in_flight(writer, run)

    finalizer =
      Task.async(fn ->
        t0 = System.monotonic_time(:nanosecond)
        result = Runtime.finalize(run)
        {result, System.monotonic_time(:nanosecond) - t0}
      end)

    wait_for_closing_key!(run.table)

    unrelated_t0 = System.monotonic_time(:nanosecond)

    {:ok, other} =
      Runtime.start(["other"], token: "unrelated-#{System.unique_integer([:positive])}")

    unrelated_ns = System.monotonic_time(:nanosecond) - unrelated_t0
    assert Runtime.snapshot(other) == %{"other" => 0}
    :ok = Runtime.stop(other)

    {finalize_result, finalize_ns} = Task.await(finalizer, 30_000)

    Process.exit(writer, :kill)

    assert inflight > 0
    assert match?({:error, {:incomplete, {:writers_not_quiesced, _count}}}, finalize_result)

    assert unrelated_ns * 4 < finalize_ns,
           "unrelated start blocked: #{unrelated_ns}ns vs finalize #{finalize_ns}ns"
  end

  test "crashed finalization waiter releases its registry claim and table" do
    token = "crashed-finalizer-#{System.unique_integer([:positive])}"
    {:ok, run} = Runtime.start(["hot"], token: token)
    writer = spawn_inflight_writer(run)
    _inflight = suspend_writer_in_flight(writer, run)

    waiter =
      spawn(fn ->
        Runtime.finalize(run)
      end)

    wait_for_closing_key!(run.table)
    monitor = Process.monitor(waiter)
    Process.exit(waiter, :kill)

    receive do
      {:DOWN, ^monitor, :process, ^waiter, _reason} -> :ok
    after
      5_000 -> raise "finalization waiter did not terminate"
    end

    # GenServer monitor cleanup must remove the token and table even though
    # the waiting caller died before finish_finalize.
    assert wait_until(fn ->
             {:ok, replacement} = Runtime.start(["site"], token: token)
             :ok = Runtime.stop(replacement)
             true
           end)

    Process.exit(writer, :kill)
  end

  test "long-lived writer across repeated runs keeps process dictionary bounded" do
    before_keys = Map.new(Process.get()) |> Map.keys() |> MapSet.new()

    Enum.each(1..200, fn iteration ->
      token = "repeat-pd-#{iteration}-#{System.unique_integer([:positive])}"
      {:ok, run} = Runtime.start(["site"], token: token)
      assert :ok = Runtime.record(token, "site")
      assert {:ok, %{"site" => 1}} = Runtime.close(run)
    end)

    added_keys =
      Process.get()
      |> Map.new()
      |> Map.keys()
      |> Enum.reject(&MapSet.member?(before_keys, &1))

    assert length(added_keys) <= 1,
           "unbounded per-run process dictionary growth: #{length(added_keys)}"
  end

  test "reused explicit token admits old embedded token into newer run and never-written process is not claimed quiescent" do
    token = "reused-embedded-#{System.unique_integer([:positive])}"
    parent = self()
    {:ok, old_run} = Runtime.start(["site"], token: token)

    idle_process =
      spawn(fn ->
        receive do
          :write_old_token ->
            Runtime.record(token, "site")
            send(parent, :idle_written)
        end
      end)

    # A live process that never wrote is not registered as a writer; this is
    # admitted-hit evidence, not proof of no future writes.
    assert {:ok, %{"site" => 0}, %{active_writers: []}} = Runtime.finalize(old_run)
    assert Process.alive?(idle_process)

    {:ok, new_run} = Runtime.start(["site"], token: token)
    send(idle_process, :write_old_token)
    assert_receive :idle_written, 5_000

    # The old embedded token is only a string; after explicit token reuse it
    # addresses the newer run even though it never belonged to that writer.
    assert Runtime.snapshot(new_run) == %{"site" => 1}
    assert :ok = Runtime.stop(new_run)
  end

  test "inventory includes zero-hit entries" do
    {:ok, run} = Runtime.start(["a", "b", "c"])

    assert Runtime.snapshot(run) == %{"a" => 0, "b" => 0, "c" => 0}
    assert :ok = Runtime.stop(run)
  end

  test "20 concurrent tasks with 1000 hits each yield exactly 20000" do
    {:ok, run} = Runtime.start(["hot", "cold"])

    1..20
    |> Enum.map(fn _ ->
      Task.async(fn ->
        for _ <- 1..1000, do: Runtime.hit(run, "hot")
      end)
    end)
    |> Enum.each(&Task.await(&1, 10_000))

    assert Runtime.snapshot(run) == %{"hot" => 20_000, "cold" => 0}
    :ok = Runtime.stop(run)
  end

  test "a second run is isolated and starts at zero" do
    {:ok, run1} = Runtime.start(["site"])
    {:ok, run2} = Runtime.start(["site"])

    Runtime.hit(run1, "site")
    Runtime.hit(run1, "site")

    assert Runtime.snapshot(run1) == %{"site" => 2}
    assert Runtime.snapshot(run2) == %{"site" => 0}

    # Hits from another process still target the run passed in.
    task = Task.async(fn -> Runtime.hit(run2, "site") end)
    Task.await(task)

    assert Runtime.snapshot(run2) == %{"site" => 1}
    assert Runtime.snapshot(run1) == %{"site" => 2}

    assert :ok = Runtime.stop(run1)
    assert :ok = Runtime.stop(run2)
  end

  test "hits through the embedded run token reach the same isolated run" do
    {:ok, run1} = Runtime.start(["a"])
    {:ok, run2} = Runtime.start(["a"])

    assert is_binary(run1.token)
    assert run1.token != run2.token

    assert :ok = Runtime.hit(run1.token, "a")
    assert Runtime.snapshot(run1) == %{"a" => 1}
    assert Runtime.snapshot(run2) == %{"a" => 0}

    assert :ok = Runtime.stop(run1)

    assert_raise ArgumentError, ~r/unknown|stopped|inactive/i, fn ->
      Runtime.hit(run1.token, "a")
    end

    assert :ok = Runtime.stop(run2)
  end

  test "unknown site IDs are rejected and not added to the inventory" do
    {:ok, run} = Runtime.start(["known"])

    assert_raise ArgumentError, ~r/unknown site/i, fn ->
      Runtime.hit(run, "missing")
    end

    assert Runtime.snapshot(run) == %{"known" => 0}
    assert_raise ArgumentError, ~r/invalid/i, fn -> Runtime.hit(run, nil) end
    :ok = Runtime.stop(run)
  end

  test "duplicate or invalid inventory IDs are rejected" do
    assert_raise ArgumentError, ~r/duplicate/i, fn -> Runtime.start(["a", "a"]) end
    assert_raise ArgumentError, ~r/invalid/i, fn -> Runtime.start(["a", ""]) end
    assert_raise ArgumentError, ~r/invalid/i, fn -> Runtime.start([:atom]) end
  end

  test "stop is idempotent, frees the run and leaks nothing into later runs" do
    {:ok, run} = Runtime.start(["x"])
    Runtime.hit(run, "x")

    assert :ok = Runtime.stop(run)
    assert :ok = Runtime.stop(run)

    assert_raise ArgumentError, ~r/stopped|inactive|unknown/i, fn ->
      Runtime.hit(run, "x")
    end

    assert_raise ArgumentError, ~r/stopped|inactive|unknown/i, fn ->
      Runtime.snapshot(run)
    end

    {:ok, next} = Runtime.start(["x"])
    assert Runtime.snapshot(next) == %{"x" => 0}
    assert :ok = Runtime.stop(next)
  end

  test "empty inventory is allowed" do
    {:ok, run} = Runtime.start([])
    assert Runtime.snapshot(run) == %{}
    :ok = Runtime.stop(run)
  end

  test "duplicate explicit token reservation is atomic across barrier-started tasks, repeated 100 times" do
    for iteration <- 1..100 do
      token = "duplicate-token-#{iteration}-#{System.unique_integer([:positive])}"
      parent = self()
      start_barrier = make_ref()

      tasks =
        for _ <- 1..20 do
          Task.async(fn ->
            send(parent, {:ready, self(), start_barrier})

            receive do
              {:go, ^start_barrier} -> :ok
            end

            try do
              Runtime.start(["site"], token: token)
            rescue
              exception in ArgumentError -> {:error, exception}
            end
          end)
        end

      for _ <- 1..20 do
        assert_receive {:ready, task_pid, ^start_barrier}, 5_000
        send(task_pid, {:go, start_barrier})
      end

      results = Enum.map(tasks, &Task.await(&1, 10_000))
      winners = Enum.filter(results, &match?({:ok, _}, &1))
      failures = Enum.filter(results, &match?({:error, %ArgumentError{}}, &1))

      assert length(winners) == 1
      assert length(failures) == 19
      [{:ok, run}] = winners
      assert Runtime.snapshot(run) == %{"site" => 0}
      assert :ok = Runtime.stop(run)
    end
  end

  test "stale stop handle cannot delete a newer run with a reused explicit token" do
    token = "reused-token-#{System.unique_integer([:positive])}"
    {:ok, old_run} = Runtime.start(["site"], token: token)
    assert :ok = Runtime.hit(old_run, "site")
    assert :ok = Runtime.stop(old_run)

    {:ok, new_run} = Runtime.start(["site"], token: token)
    assert :ok = Runtime.hit(new_run, "site")

    # Stale handle stop must only affect the old generation.
    assert :ok = Runtime.stop(old_run)
    assert Runtime.snapshot(new_run) == %{"site" => 1}
    assert :ok = Runtime.hit(new_run.token, "site")
    assert Runtime.snapshot(new_run) == %{"site" => 2}

    assert_raise ArgumentError, ~r/stopped|closed|inactive|invalid/i, fn ->
      Runtime.snapshot(old_run)
    end

    assert :ok = Runtime.stop(new_run)
  end

  test "registry owner failure is visible in an isolated BEAM process" do
    ebin = Application.app_dir(:hering, "ebin")

    script = ~S"""
    {:ok, run} = Hering.Runtime.start(["site"], token: "registry-failure")
    registry = Process.whereis(Hering.Runtime.Registry)
    monitor = Process.monitor(registry)
    Process.exit(registry, :kill)
    receive do
      {:DOWN, ^monitor, :process, ^registry, :killed} -> :ok
    after
      5000 -> raise "registry owner did not terminate"
    end
    unless Process.whereis(Hering.Runtime.Registry) == nil, do: raise("registry still registered")
    unless :ets.info(run.table) == :undefined, do: raise("stale run table survived registry death")
    try do
      Hering.Runtime.snapshot(run)
      raise "snapshot must fail after registry owner death"
    rescue
      ArgumentError -> :ok
    end
    {:error, reason} = Hering.Runtime.close(run)
    unless reason in [:closed, :registry_unavailable] or match?({:incomplete, _}, reason) do
      raise "unexpected close error: #{inspect(reason)}"
    end
    {:ok, next} = Hering.Runtime.start(["site"], token: "registry-recovered")
    unless Hering.Runtime.snapshot(next) == %{"site" => 0}, do: raise("new run not isolated")
    :ok = Hering.Runtime.stop(next)
    try do
      Hering.Runtime.hit(run.token, "site")
      raise "old token must not be valid after registry restart"
    rescue
      ArgumentError -> :ok
    end
    IO.puts("REGISTRY_FAILURE_OK")
    """

    {output, status} =
      System.cmd(System.find_executable("elixir"), ["-pa", ebin, "-e", script],
        stderr_to_stdout: true
      )

    assert status == 0, output
    assert output =~ "REGISTRY_FAILURE_OK"
  end

  test "late injected record calls do not raise after close and unknown tokens are ignored" do
    token = "late-record-#{System.unique_integer([:positive])}"
    {:ok, run} = Runtime.start(["site"], token: token)
    assert :ok = Runtime.hit(run, "site")
    assert :ok = Runtime.stop(run)

    assert :ok = Runtime.record(token, "site")
    assert :ok = Runtime.record("never-active-#{System.unique_integer([:positive])}", "site")
    assert :ok = Runtime.record(token, "missing")

    {:ok, next} = Runtime.start(["site"], token: "next-run-#{System.unique_integer([:positive])}")
    assert :ok = Runtime.record(token, "site")
    assert Runtime.snapshot(next) == %{"site" => 0}
    assert :ok = Runtime.stop(next)
  end

  test "20 concurrent tasks with 1000 recorded hits each yield exactly 20000 at close" do
    token = "recorded-#{System.unique_integer([:positive])}"
    {:ok, run} = Runtime.start(["hot", "cold"], token: token)

    1..20
    |> Enum.map(fn _ ->
      Task.async(fn ->
        for _ <- 1..1000, do: Runtime.record(token, "hot")
      end)
    end)
    |> Enum.each(&Task.await(&1, 10_000))

    assert {:ok, %{"hot" => 20_000, "cold" => 0}} = Runtime.close(run)
    assert {:error, :closed} = Runtime.close(run)
    assert :ok = Runtime.stop(run)
  end

  test "instrumented code does not raise on late hits after its runtime stops" do
    source = """
    defmodule HeringRuntimeLateHitFixture do
      def run(x), do: if(x, do: :yes, else: :no)
    end
    """

    token = Runtime.new_token()
    assert {:ok, instrumented} = Instrumenter.instrument(source, "lib/late.ex", token)

    compiled =
      Instrumenter.to_compilable(instrumented.ast)
      |> Code.compile_quoted("lib/late.ex")
      |> Enum.map(fn {module, _binary} -> module end)

    try do
      ids =
        instrumented.sites
        |> Enum.reject(&(&1["kind"] == "line"))
        |> Enum.map(& &1["id"])

      {:ok, run} = Runtime.start(ids, token: token)
      assert :ok = Runtime.stop(run)
      late_module = HeringRuntimeLateHitFixture
      assert apply(late_module, :run, [true]) == :yes
      assert apply(late_module, :run, [false]) == :no
    after
      Enum.each(compiled, fn module ->
        :code.purge(module)
        :code.delete(module)
      end)
    end
  end

  test "unexpected record counter failures invalidate evidence instead of being dropped" do
    token = "invalidated-#{System.unique_integer([:positive])}"
    {:ok, run} = Runtime.start(["site"], token: token)
    assert :ok = Runtime.record(token, "unknown-site")
    assert {:error, {:incomplete, _reason}} = Runtime.close(run)
    assert {:error, :closed} = Runtime.close(run)
    assert_raise ArgumentError, ~r/closed|stopped|invalid/i, fn -> Runtime.snapshot(run) end
  end

  test "unjoined writer process makes finalization fail closed instead of claiming exact counts" do
    token = "active-writer-#{System.unique_integer([:positive])}"
    {:ok, run} = Runtime.start(["site"], token: token)
    parent = self()
    ready = make_ref()
    release = make_ref()

    writer =
      spawn(fn ->
        Runtime.record(token, "site")
        send(parent, {:writer_ready, self(), ready})

        receive do
          {:release, ^release} -> :ok
        end

        Runtime.record(token, "site")
        send(parent, {:writer_done, ready})
      end)

    assert_receive {:writer_ready, ^writer, ^ready}, 5_000
    assert {:error, {:incomplete, {:active_writers, [^writer]}}} = Runtime.close(run)

    send(writer, {:release, release})
    assert_receive {:writer_done, ^ready}, 5_000

    assert {:error, :closed} = Runtime.close(run)
    assert_raise ArgumentError, ~r/closed|stopped|invalid/i, fn -> Runtime.snapshot(run) end
  end

  test "invalidated active run cannot produce successful finalized evidence" do
    token = "invalidated-finalize-#{System.unique_integer([:positive])}"
    {:ok, run} = Runtime.start(["site"], token: token)

    parent = self()
    barrier = make_ref()

    invalidator =
      Task.async(fn ->
        send(parent, {:invalidator_ready, self(), barrier})

        receive do
          {:invalidate, ^barrier} -> Runtime.record(token, "unknown-site")
        end
      end)

    invalidator_pid = invalidator.pid
    assert_receive {:invalidator_ready, ^invalidator_pid, ^barrier}, 5_000
    send(invalidator_pid, {:invalidate, barrier})
    assert :ok = Task.await(invalidator, 5_000)

    assert {:error, {:incomplete, _reason}} = Runtime.close(run)
    assert {:error, :closed} = Runtime.close(run)
    assert_raise ArgumentError, ~r/closed|stopped|invalid/i, fn -> Runtime.snapshot(run) end
  end

  test "late writer after finalization never raises and does not affect a new run" do
    token = "late-writer-#{System.unique_integer([:positive])}"
    {:ok, run} = Runtime.start(["site"], token: token)
    assert {:ok, %{"site" => 0}} = Runtime.close(run)

    parent = self()
    barrier = make_ref()

    writer =
      Task.async(fn ->
        send(parent, {:late_writer_ready, self(), barrier})

        receive do
          {:record, ^barrier} -> Runtime.record(token, "site")
        end
      end)

    writer_pid = writer.pid
    assert_receive {:late_writer_ready, ^writer_pid, ^barrier}, 5_000
    send(writer_pid, {:record, barrier})
    assert :ok = Task.await(writer, 5_000)
    assert {:error, :closed} = Runtime.close(run)

    {:ok, next} = Runtime.start(["site"], token: "next-#{token}")
    assert Runtime.snapshot(next) == %{"site" => 0}
    assert :ok = Runtime.stop(next)
  end

  test "concurrent finalization has exactly one winner and exact joined counts, repeated 100 times" do
    for iteration <- 1..100 do
      token = "finalize-#{iteration}-#{System.unique_integer([:positive])}"
      {:ok, run} = Runtime.start(["hot", "cold"], token: token)

      1..5
      |> Enum.map(fn _ ->
        Task.async(fn ->
          for _ <- 1..10, do: Runtime.hit(run, "hot")
        end)
      end)
      |> Enum.each(&Task.await(&1, 10_000))

      parent = self()
      barrier = make_ref()

      closers =
        for _ <- 1..10 do
          Task.async(fn ->
            send(parent, {:closer_ready, self(), barrier})

            receive do
              {:close, ^barrier} -> Runtime.close(run)
            end
          end)
        end

      for _ <- 1..10 do
        assert_receive {:closer_ready, pid, ^barrier}, 5_000
        send(pid, {:close, barrier})
      end

      results = Enum.map(closers, &Task.await(&1, 10_000))
      successes = Enum.filter(results, &match?({:ok, _}, &1))
      errors = Enum.filter(results, &match?({:error, _}, &1))

      assert length(successes) == 1
      assert length(errors) == 9
      assert [{:ok, counts}] = successes
      assert counts == %{"hot" => 50, "cold" => 0}
      assert :ok = Runtime.stop(run)
    end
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

  defp suspend_writer_in_flight(writer, run, deadline \\ nil) do
    deadline = deadline || System.monotonic_time(:millisecond) + 5_000

    cond do
      System.monotonic_time(:millisecond) >= deadline ->
        raise "could not suspend writer inside an admitted hit"

      not Process.alive?(writer) ->
        raise "writer exited before suspension"

      true ->
        :erlang.suspend_process(writer)

        count =
          case :ets.lookup(run.table, :"$hering_writers_active") do
            [{:"$hering_writers_active", value}] when is_integer(value) and value > 0 -> value
            _other -> 0
          end

        if count > 0 do
          count
        else
          :erlang.resume_process(writer)
          Process.sleep(1)
          suspend_writer_in_flight(writer, run, deadline)
        end
    end
  end

  defp wait_for_closing_key!(table, deadline \\ nil) do
    deadline = deadline || System.monotonic_time(:millisecond) + 5_000

    if System.monotonic_time(:millisecond) >= deadline do
      raise "finalizer did not mark the run closing"
    end

    case :ets.lookup(table, :"$hering_closing") do
      [{:"$hering_closing", true}] ->
        :ok

      _other ->
        Process.sleep(1)
        wait_for_closing_key!(table, deadline)
    end
  rescue
    ArgumentError -> :ok
  end

  defp wait_until(fun, attempts \\ 1_000) do
    try do
      if fun.() do
        true
      else
        Process.sleep(5)
        wait_until(fun, attempts - 1)
      end
    rescue
      exception in ArgumentError ->
        if attempts > 0 do
          Process.sleep(5)
          wait_until(fun, attempts - 1)
        else
          reraise exception, __STACKTRACE__
        end
    end
  end
end
