defmodule Hering.RuntimeTest do
  use ExUnit.Case, async: true

  alias Hering.Runtime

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
end
