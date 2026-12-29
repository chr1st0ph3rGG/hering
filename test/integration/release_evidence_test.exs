defmodule Hering.ReleaseEvidenceTest do
  use ExUnit.Case, async: false

  alias Hering.{Gate, Report, Runtime, Session}

  @moduletag :integration
  @moduletag timeout: 240_000

  @fixture_file "test/fixtures/release_review_fixture.ex"

  @fixture_source """
  defmodule HeringReleaseReviewFixture do
    def run("then"), do: choose(true)
    def run("else"), do: choose(false)

    def choose(flag) do
      if flag do
        :yes
      else
        :no
      end
    end
  end
  """

  @complete Map.new(~w(line statement function branch condition), &{&1, "complete"})

  defp independent_branch_expectation(scenario) do
    case scenario do
      "then" ->
        %{
          result: :yes,
          branches: %{{6, "then"} => 1, {6, "else"} => 0},
          conditions: %{{6, true} => 1, {6, false} => 0}
        }

      "else" ->
        %{
          result: :no,
          branches: %{{6, "then"} => 0, {6, "else"} => 1},
          conditions: %{{6, true} => 0, {6, false} => 1}
        }
    end
  end

  defp check_independent_fixture(report, scenario) do
    expected = independent_branch_expectation(scenario)
    sites = report["sites"]

    branches =
      sites
      |> Enum.filter(&(&1["kind"] == "branch" and &1["line"] == 6))
      |> Map.new(&{{&1["line"], &1["outcome"]}, &1["hits"]})

    conditions =
      sites
      |> Enum.filter(&(&1["kind"] == "condition" and &1["line"] == 6))
      |> Map.new(&{{&1["line"], &1["outcome"] == "true"}, &1["hits"]})

    cond do
      report["result"] !== expected.result ->
        {:error, :result_mismatch}

      branches != expected.branches ->
        {:error, {:branch_mismatch, expected.branches, branches}}

      conditions != expected.conditions ->
        {:error, {:condition_mismatch, expected.conditions, conditions}}

      true ->
        :ok
    end
  end

  defp tmp_root(name, files) do
    root =
      Path.join(System.tmp_dir!(), "hering_release_#{name}_#{System.unique_integer([:positive])}")

    File.mkdir_p!(root)
    on_exit(fn -> File.rm_rf!(root) end)

    Enum.each(files, fn {rel, content} ->
      path = Path.join(root, rel)
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, content)
    end)

    root
  end

  defp report_for(scenario) do
    assert {:ok, session} = Session.start_source(@fixture_source, @fixture_file)
    result = apply(session.module, :run, [scenario])
    assert {:ok, report} = Session.finish(session, result)
    report
  end

  test "independent regression fixture: missing branch inventory is caught, fresh complete fixture passes" do
    for scenario <- ~w(then else) do
      report = report_for(scenario)
      assert check_independent_fixture(report, scenario) == :ok
      assert report["completeness"] == @complete
    end

    report = report_for("then")
    root = tmp_root("fresh", [{@fixture_file, @fixture_source}])

    assert Report.verify_sources(report, root) == :ok

    assert {:ok, gate} =
             Gate.evaluate(report, %{
               thresholds: %{
                 "line" => 10,
                 "statement" => 10,
                 "function" => 10,
                 "branch" => 10,
                 "condition" => 10
               },
               source_root: root
             })

    assert gate["passed"] == true

    # Negative control: a report whose inventory silently drops a branch site is
    # caught by the independent expectation even after its summary is re-derived.
    dropped =
      report
      |> Map.update!("sites", fn sites ->
        Enum.reject(sites, &(&1["kind"] == "branch" and &1["outcome"] == "else"))
      end)
      |> then(fn partial ->
        partial =
          Report.build(
            partial["files"],
            partial["sites"],
            partial["unsupported"],
            partial["excluded"],
            @complete
          )

        Map.put(partial, "result", report["result"])
      end)
      |> Report.put_provenance(%{"mode" => "files", "files" => [@fixture_file]})

    assert {:error, {:branch_mismatch, _, _}} = check_independent_fixture(dropped, "then")
  end

  test "negative control: unknown completeness is rejected by the gate while complete passes" do
    report = report_for("then")

    assert {:ok, _} =
             Gate.evaluate(report, %{
               thresholds: %{"branch" => 10},
               required: ["branch"],
               allow_zero_denominator: true
             })

    unknown =
      Map.put(
        report,
        "completeness",
        Map.new(~w(line statement function branch condition), &{&1, "unknown"})
      )

    assert {:error, result} =
             Gate.evaluate(unknown, %{
               thresholds: %{"branch" => 10},
               required: ["branch"],
               allow_zero_denominator: true
             })

    assert Enum.any?(result["failures"], &(&1["reason"] == "unknown_completeness"))
  end

  defp measure_max_stack(source, module, depth) do
    purge(module)
    [{^module, _}] = Code.compile_string(source, "release_probe_#{module}.ex")
    parent = self()

    spawn(fn ->
      Process.put(:max_stack, 0)
      apply(module, :loop, [depth])
      send(parent, {:measured, Process.get(:max_stack)})
    end)

    stack =
      receive do
        {:measured, stack} -> stack
      after
        20_000 -> flunk("stack probe timed out")
      end

    purge(module)
    stack
  end

  test "negative control: tail-call degradation detector separates baseline from a post-call wrapper" do
    baseline_source = """
    defmodule HeringReleaseTailBaseline do
      def loop(n) do
        stack = elem(Process.info(self(), :stack_size), 1)
        if stack > Process.get(:max_stack, 0), do: Process.put(:max_stack, stack)
        n > 0 && loop(n - 1)
      end
    end
    """

    degraded_source = """
    defmodule HeringReleaseTailDegraded do
      def loop(n) do
        stack = elem(Process.info(self(), :stack_size), 1)
        if stack > Process.get(:max_stack, 0), do: Process.put(:max_stack, stack)

        if n > 0 do
          Process.put(:tail_value, loop(n - 1))
        else
          false
        end
      end
    end
    """

    baseline = measure_max_stack(baseline_source, HeringReleaseTailBaseline, 5_000)
    degraded = measure_max_stack(degraded_source, HeringReleaseTailDegraded, 5_000)

    detector = fn measurement, reference ->
      if measurement <= reference + 512, do: :ok, else: {:error, :tail_call_degraded}
    end

    assert detector.(baseline, baseline) == :ok
    assert {:error, :tail_call_degraded} = detector.(degraded, baseline)
    assert degraded > baseline * 5
  end

  test "negative control: same-token race allows exactly one winner and rejects a non-atomic control" do
    token = "release-race-#{System.unique_integer([:positive])}"
    parent = self()
    barrier = make_ref()

    tasks =
      for _ <- 1..20 do
        Task.async(fn ->
          send(parent, {:ready, self(), barrier})

          receive do
            {:go, ^barrier} -> :ok
          end

          try do
            Runtime.start(["site"], token: token)
          rescue
            exception in ArgumentError -> {:error, exception}
          end
        end)
      end

    for _ <- 1..20 do
      assert_receive {:ready, pid, ^barrier}, 5_000
      send(pid, {:go, barrier})
    end

    results = Enum.map(tasks, &Task.await(&1, 10_000))

    single_winner_gate = fn results ->
      length(Enum.filter(results, &match?({:ok, _}, &1))) == 1
    end

    assert single_winner_gate.(results)
    [{:ok, run}] = Enum.filter(results, &match?({:ok, _}, &1))
    assert :ok = Runtime.stop(run)

    # Deliberately non-atomic control: two winners must fail the same gate.
    refute single_winner_gate.([{:ok, :one}, {:ok, :two}])
  end

  test "negative control: failed worker publishes no stale report and stale provenance is rejected" do
    root =
      Path.join(System.tmp_dir!(), "hering_release_worker_#{System.unique_integer([:positive])}")

    File.mkdir_p!(root)
    on_exit(fn -> File.rm_rf!(root) end)

    File.write!(Path.join(root, "mix.exs"), """
    defmodule HeringReleaseWorker.MixProject do
      use Mix.Project

      def project do
        [
          app: :hering_release_worker,
          version: "0.1.0",
          elixir: "~> 1.18",
          start_permanent: false,
          deps: [{:hering, path: #{inspect(File.cwd!())}}]
        ]
      end

      def application, do: [extra_applications: [:logger]]
    end
    """)

    File.mkdir_p!(Path.join(root, "lib"))
    File.write!(Path.join(root, "lib/broken.ex"), "defmodule Broken do\n  def oops( do\nend\n")
    File.mkdir_p!(Path.join(root, "test"))
    File.write!(Path.join(root, "test/test_helper.exs"), "ExUnit.start()\n")
    File.mkdir_p!(Path.join(root, "cover"))
    stale_report = Path.join(root, "cover/hering.json")
    File.write!(stale_report, "{\"stale\":true}\n")

    {output, status} =
      System.cmd("mix", ["hering"], cd: root, stderr_to_stdout: true, env: [{"MIX_ENV", "test"}])

    assert status != 0, output
    refute File.exists?(stale_report)
    refute File.dir?(Path.join(root, "cover/.hering-publish.lock"))

    source_root =
      tmp_root("stale", [{"lib/demo.ex", "defmodule Demo do\n  def run, do: :ok\nend\n"}])

    file = Report.file("lib/demo.ex", "defmodule Demo do\n  def run, do: :ok\nend\n")

    report =
      Report.build([file], [], [], [], @complete)
      |> Report.put_provenance(%{"mode" => "files", "files" => ["lib/demo.ex"]})

    assert Report.verify_sources(report, source_root) == :ok

    File.write!(
      Path.join(source_root, "lib/demo.ex"),
      "defmodule Demo do\n  def run, do: :stale\nend\n"
    )

    assert {:error, {:source_hash_mismatch, "lib/demo.ex", _, _}} =
             Report.verify_sources(report, source_root)

    assert {:error, gate_result} =
             Gate.evaluate(report, %{
               thresholds: %{},
               required: [],
               source_root: source_root,
               strict_unsupported: false
             })

    assert Enum.any?(gate_result["failures"], &(&1["reason"] == "source_hash_mismatch"))
  end

  defp purge(module) do
    :code.purge(module)
    :code.delete(module)
  end
end
