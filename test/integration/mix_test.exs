defmodule Hering.MixIntegrationTest do
  use ExUnit.Case, async: false

  @moduletag :integration
  @moduletag timeout: 180_000

  defp hering_root, do: File.cwd!()

  defp new_project(name, opts \\ []) do
    dir =
      Path.join(
        System.tmp_dir!(),
        "hering_mix_#{name}_#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    coverage_line =
      case Keyword.get(opts, :test_coverage, :hering) do
        :default ->
          ""

        :hering ->
          coverage_config =
            case Keyword.get(opts, :coverage_output) do
              nil -> "tool: Hering.MixAdapter"
              output -> "tool: Hering.MixAdapter, output: #{inspect(output)}"
            end

          "          test_coverage: [#{coverage_config}]\n"
      end

    mix_exs = """
    defmodule HeringDemo.MixProject do
      use Mix.Project

      def project do
        [
          app: :hering_demo,
          version: "0.1.0",
          elixir: "~> 1.18",
          start_permanent: false,
          deps: deps(),
    #{coverage_line}        ]
      end

      def application do
        [extra_applications: [:logger]]
      end

      defp deps do
        [{:hering, path: #{inspect(hering_root())}}]
      end
    end
    """

    write!(dir, "mix.exs", mix_exs)

    write!(dir, "lib/hering_demo/counter.ex", """
    defmodule HeringDemo.Counter do
      def classify(n) do
        if n > 0 do
          :positive
        else
          :non_positive
        end
      end

      def both(a, b), do: _ = a and b

      def slow_bump(0), do: :done

      def slow_bump(n) do
        :ok
        slow_bump(n - 1)
      end
    end
    """)

    write!(dir, "lib/hering_demo/uncalled.ex", """
    defmodule HeringDemo.Uncalled do
      def never do
        :never
      end
    end
    """)

    write!(dir, "test/test_helper.exs", "ExUnit.start()\n")

    write!(dir, "test/counter_test.exs", """
    defmodule HeringDemo.CounterTest do
      use ExUnit.Case, async: true

      alias HeringDemo.Counter

      test "positive classification" do
        assert Counter.classify(1) == :positive
        assert Counter.both(true, false) == false
      end

      test "non positive classification" do
        assert Counter.classify(0) == :non_positive
        assert Counter.both(false, true) == false
      end

      test "concurrent hits" do
        1..10
        |> Enum.map(fn _ ->
          Task.async(fn ->
            for _ <- 1..100, do: Counter.slow_bump(1)
          end)
        end)
        |> Enum.each(&Task.await(&1, 30_000))

        assert true
      end
    end
    """)

    if Keyword.get(opts, :failing, false) do
      write!(dir, "test/failing_test.exs", """
      defmodule HeringDemo.FailingTest do
        use ExUnit.Case, async: true

        test "intentionally fails" do
          assert 1 == 2
        end
      end
      """)
    end

    dir
  end

  defp write!(dir, rel, content) do
    path = Path.join(dir, rel)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, content)
  end

  defp mix(dir, args, opts \\ []) do
    System.cmd("mix", args, [cd: dir, stderr_to_stdout: true] ++ opts)
  end

  defp mix_script(dir, script, env \\ []) do
    prelude = """
    _root = :code.root_dir() |> to_string()
    for ebin <- Path.wildcard(Path.join([_root, "lib", "*", "ebin"])) do
      if not Enum.member?(:code.get_path(), String.to_charlist(ebin)),
        do: :code.add_pathz(String.to_charlist(ebin))
    end
    Application.ensure_all_started(:crypto)
    """

    System.cmd(
      "mix",
      ["run", "--no-compile", "--no-deps-check", "-e", prelude <> script],
      cd: dir,
      stderr_to_stdout: true,
      env: [{"MIX_ENV", "test"} | env]
    )
  end

  defp wait_for_path(task, pattern, timeout) do
    deadline = System.monotonic_time(:millisecond) + timeout
    do_wait_for_path(task, pattern, deadline)
  end

  defp do_wait_for_path(task, pattern, deadline) do
    case Path.wildcard(pattern, match_dot: true) do
      [path | _] ->
        path

      [] ->
        case Task.yield(task, 0) do
          nil ->
            if System.monotonic_time(:millisecond) >= deadline do
              flunk("timed out waiting for #{pattern}")
            else
              Process.sleep(5)
              do_wait_for_path(task, pattern, deadline)
            end

          {:ok, {output, status}} ->
            flunk("mix hering exited with status #{status} before #{pattern}: #{output}")

          {:exit, reason} ->
            flunk("mix hering exited before #{pattern}: #{inspect(reason)}")
        end
    end
  end

  defp expected_function_sites do
    [
      {"counter.ex", 2, 3, 2},
      {"counter.ex", 10, 3, 2},
      {"counter.ex", 12, 3, 1000},
      {"counter.ex", 14, 3, 1000},
      {"uncalled.ex", 2, 3, 0}
    ]
  end

  defp assert_valid_report!(dir, report_rel \\ "cover/hering.json") do
    path = Path.join(dir, report_rel)
    assert File.exists?(path), "expected report at #{path}"

    report = path |> File.read!() |> JSON.decode!()
    assert Hering.Report.validate!(report) == report

    assert Enum.map(report["files"], & &1["path"]) == [
             "lib/hering_demo/counter.ex",
             "lib/hering_demo/uncalled.ex"
           ]

    for file <- report["files"] do
      source = File.read!(Path.join(dir, file["path"]))
      assert file["sha256"] == Base.encode16(:crypto.hash(:sha256, source), case: :lower)
    end

    assert report["unsupported"] == []
    assert function_sites(report) == expected_function_sites()
    report
  end

  defp report!(dir) do
    path = Path.join(dir, "cover/hering.json")
    assert File.exists?(path), "expected report at #{path}"
    path |> File.read!() |> JSON.decode!()
  end

  defp snapshot(dir) do
    ["lib", "test", "_build/test/lib/hering_demo/ebin"]
    |> Enum.flat_map(fn sub ->
      Path.wildcard(Path.join(dir, sub <> "/**"), match_dot: true)
    end)
    |> Enum.filter(&File.regular?/1)
    |> Enum.map(fn path ->
      {Path.relative_to(path, dir), :crypto.hash(:sha256, File.read!(path))}
    end)
    |> Enum.sort()
  end

  defp function_sites(report) do
    report["sites"]
    |> Enum.filter(&(&1["kind"] == "function"))
    |> Enum.map(fn site ->
      {Path.basename(site["file"]), site["line"], site["column"], site["hits"]}
    end)
    |> Enum.sort()
  end

  test "mix hering runs tests with instrumentation, uncalled module, exact concurrent hits" do
    dir = new_project("standalone")

    {compile_output, 0} = mix(dir, ["compile"], env: [{"MIX_ENV", "test"}])
    assert compile_output =~ "Generated hering_demo app"
    before = snapshot(dir)

    {output, status} = mix(dir, ["hering"])

    assert status == 0, "mix hering failed: #{output}"
    assert output =~ "Result: 3 passed" or output =~ "3 tests, 0 failures"
    assert snapshot(dir) == before

    report = report!(dir)

    assert Enum.map(report["files"], & &1["path"]) == [
             "lib/hering_demo/counter.ex",
             "lib/hering_demo/uncalled.ex"
           ]

    assert Enum.all?(report["files"], &String.starts_with?(&1["path"], "lib/"))
    refute Enum.any?(report["files"], &(&1["path"] =~ "hering/lib"))

    for file <- report["files"] do
      source = File.read!(Path.join(dir, file["path"]))
      assert file["sha256"] == Base.encode16(:crypto.hash(:sha256, source), case: :lower)
    end

    assert report["unsupported"] == []
    assert report["excluded"] == []

    assert function_sites(report) == [
             {"counter.ex", 2, 3, 2},
             {"counter.ex", 10, 3, 2},
             {"counter.ex", 12, 3, 1000},
             {"counter.ex", 14, 3, 1000},
             {"uncalled.ex", 2, 3, 0}
           ]

    assert report["summary"]["function"] == %{
             "covered" => 4,
             "total" => 5,
             "percent" => 80.0
           }

    uncalled_sites = Enum.filter(report["sites"], &(&1["file"] == "lib/hering_demo/uncalled.ex"))
    assert Enum.all?(uncalled_sites, &(&1["hits"] == 0))
    assert length(uncalled_sites) == 3
  end

  test "mix test --cover with Hering.MixAdapter writes the canonical report without mutating beams" do
    dir = new_project("cover_adapter")

    {_compile_output, 0} = mix(dir, ["compile"], env: [{"MIX_ENV", "test"}])
    before = snapshot(dir)

    {output, status} = mix(dir, ["test", "--cover"])

    assert status == 0, "mix test --cover failed: #{output}"
    assert output =~ "Hering coverage report: cover/hering.json"
    assert snapshot(dir) == before

    report = report!(dir)
    assert report["unsupported"] == []

    assert function_sites(report) == [
             {"counter.ex", 2, 3, 2},
             {"counter.ex", 10, 3, 2},
             {"counter.ex", 12, 3, 1000},
             {"counter.ex", 14, 3, 1000},
             {"uncalled.ex", 2, 3, 0}
           ]

    assert Enum.map(report["files"], & &1["path"]) == [
             "lib/hering_demo/counter.ex",
             "lib/hering_demo/uncalled.ex"
           ]
  end

  test "separate isolated reference cover line parity and result equality" do
    dir = new_project("separate_cover_parity", test_coverage: :default)

    write!(dir, "test/test_helper.exs", """
    File.write!(Path.join(File.cwd!(), "suite_runs.log"), "run\\n", [:append])
    ExUnit.start()
    """)

    {cover_output, 0} =
      mix(dir, ["test", "--cover", "--export-coverage", "bench_native"],
        env: [{"MIX_ENV", "test"}]
      )

    assert cover_output =~ "passed" or cover_output =~ "0 failures"

    assert File.read!(Path.join(dir, "suite_runs.log"))
           |> String.split("\n", trim: true)
           |> length() == 1

    oracle_json = Path.join(dir, "oracle_cover.json")
    export_script = Path.expand("benchmarks/ecosystem/export_native.exs")

    {_export_output, 0} =
      System.cmd(
        "elixir",
        [export_script, Path.join(dir, "cover/bench_native.coverdata"), oracle_json, dir],
        cd: dir,
        stderr_to_stdout: true
      )

    native = oracle_json |> File.read!() |> JSON.decode!()
    assert native["errors"] == []
    assert native["unmapped_modules"] == []
    File.rm!(Path.join(dir, "suite_runs.log"))

    {worker_output, 0} = mix(dir, ["hering"], env: [{"MIX_ENV", "test"}])
    assert worker_output =~ "Hering coverage report"

    assert File.read!(Path.join(dir, "suite_runs.log"))
           |> String.split("\n", trim: true)
           |> length() == 2

    report = report!(dir)
    assert Hering.Report.validate!(report) == report

    native_lines =
      for {file, lines} <- native["files"], {line, hits} <- lines, into: %{} do
        {{file, String.to_integer(line)}, hits}
      end

    hering_lines =
      report["sites"]
      |> Enum.filter(&(&1["kind"] == "line"))
      |> Map.new(fn site -> {{site["file"], site["line"]}, site["hits"]} end)

    assert hering_lines == native_lines

    assert report["provenance"]["instrumentation"]["config"]["line_backend"] ==
             "otp_cover_separate_run"

    assert report["provenance"]["instrumentation"]["config"]["line_origin"] ==
             "isolated_mix_test_cover_reference"

    assert function_sites(report) == expected_function_sites()
  end

  test "separate reference line stays complete when Hering reports AST statement unsupported" do
    dir = new_project("separate_line_ast_unsupported")

    write!(dir, "lib/hering_demo/default_arg.ex", """
    defmodule HeringDemo.DefaultArg do
      def greet(name \\\\ String.upcase("issue54")) do
        if name == "ISSUE54", do: :matched, else: :other
      end
    end
    """)

    write!(dir, "test/default_arg_test.exs", """
    defmodule HeringDemo.DefaultArgTest do
      use ExUnit.Case, async: true

      test "greet" do
        assert HeringDemo.DefaultArg.greet("ISSUE54") == :matched
        assert HeringDemo.DefaultArg.greet("other") == :other
      end
    end
    """)

    {_compile_output, 0} = mix(dir, ["compile"], env: [{"MIX_ENV", "test"}])
    {output, status} = mix(dir, ["hering"], env: [{"MIX_ENV", "test"}])
    assert status == 0, output

    report = report!(dir)

    assert report["completeness"]["line"] == "complete"
    assert report["completeness"]["statement"] == "incomplete"

    assert Enum.any?(
             report["unsupported"],
             &(&1["kind"] == "statement" and &1["file"] == "lib/hering_demo/default_arg.ex")
           )

    assert report["provenance"]["instrumentation"]["config"]["line_backend"] ==
             "otp_cover_separate_run"

    assert {:ok, gate} =
             Hering.Gate.evaluate(report, %{
               thresholds: %{"line" => "50"},
               required: ["line"],
               strict_unsupported: false
             })

    assert gate["metrics"]["line"]["passed"]

    assert {:error, strict_gate} =
             Hering.Gate.evaluate(report, %{
               thresholds: %{"line" => "50"},
               required: ["line"],
               strict_unsupported: true
             })

    assert strict_gate["metrics"]["line"]["passed"]

    assert Enum.any?(
             strict_gate["failures"],
             &(&1["metric"] == "statement" and &1["reason"] == "unsupported_coverage")
           )
  end

  test "separate reference line stays complete when Hering active writer downgrades AST metrics" do
    dir = new_project("separate_line_active_writer")

    write!(dir, "lib/hering_demo/linger.ex", """
    defmodule HeringDemo.Linger do
      def touch do
        if 1 == 1 do
          :ok
        else
          :no
        end
      end
    end
    """)

    write!(dir, "test/active_writer_test.exs", """
    defmodule HeringDemo.ActiveWriterTest do
      use ExUnit.Case, async: false

      test "leaves a known writer active at finalization" do
        parent = self()

        spawn(fn ->
          HeringDemo.Linger.touch()
          send(parent, :touched)
          Process.sleep(:infinity)
        end)

        assert_receive :touched, 1_000
      end
    end
    """)

    {_compile_output, 0} = mix(dir, ["compile"], env: [{"MIX_ENV", "test"}])
    {output, status} = mix(dir, ["hering"], env: [{"MIX_ENV", "test"}])
    assert status == 0, output
    assert output =~ "active writer process"

    report = report!(dir)

    assert report["completeness"] == %{
             "line" => "complete",
             "statement" => "incomplete",
             "function" => "incomplete",
             "branch" => "incomplete",
             "condition" => "incomplete"
           }

    assert report["unsupported"] == []

    assert {:ok, gate} =
             Hering.Gate.evaluate(report, %{
               thresholds: %{"line" => "1"},
               required: ["line"],
               strict_unsupported: false
             })

    assert gate["metrics"]["line"]["passed"]

    assert {:error, strict_gate} =
             Hering.Gate.evaluate(report, %{
               thresholds: %{"line" => "1"},
               required: ["line"],
               strict_unsupported: true
             })

    assert strict_gate["metrics"]["line"]["passed"]

    assert Enum.sort(Enum.map(strict_gate["failures"], & &1["metric"])) ==
             ~w(branch condition function statement)
  end

  test "differing baseline and worker test results publish no combined report" do
    dir = new_project("separate_result_mismatch")

    write!(dir, "test/flaky_result_test.exs", """
    defmodule HeringDemo.FlakyResultTest do
      use ExUnit.Case, async: false

      test "passes only on first isolated execution" do
        marker = Path.join(File.cwd!(), "first_run.marker")

        if File.exists?(marker) do
          flunk("second isolated run differs from baseline")
        else
          File.write!(marker, "ran")
          assert true
        end
      end
    end
    """)

    {output, status} = mix(dir, ["hering"], env: [{"MIX_ENV", "test"}])

    assert status != 0
    assert output =~ "test results differ"
    refute File.exists?(Path.join(dir, "cover/hering.json"))
  end

  test "source modification during the reference run publishes no combined report" do
    dir = new_project("separate_source_mismatch")
    counter_path = Path.join(dir, "lib/hering_demo/counter.ex")
    original_counter = File.read!(counter_path)
    modified_counter = "# modified between isolated runs\n" <> original_counter

    write!(dir, "test/source_mutation_test.exs", """
    defmodule HeringDemo.SourceMutationTest do
      use ExUnit.Case, async: false

      test "persists a source modification during the reference run" do
        marker = Path.join(File.cwd!(), "source_mutated.marker")

        unless File.exists?(marker) do
          File.write!(marker, "mutated")

          File.write!(
            Path.join(File.cwd!(), "lib/hering_demo/counter.ex"),
            #{inspect(modified_counter)}
          )
        end

        assert HeringDemo.Counter.classify(1) == :positive
      end
    end
    """)

    {output, status} = mix(dir, ["hering"], env: [{"MIX_ENV", "test"}])

    assert status != 0, output
    assert output =~ "source manifest"
    refute File.exists?(Path.join(dir, "cover/hering.json"))
  end

  test "source modification between the reference and worker runs publishes no combined report" do
    dir = new_project("separate_between_runs_source_mismatch")
    counter_path = Path.join(dir, "lib/hering_demo/counter.ex")
    modified_counter = "# modified between isolated runs\n" <> File.read!(counter_path)

    task = Task.async(fn -> mix(dir, ["hering"], env: [{"MIX_ENV", "test"}]) end)

    reference_manifest =
      wait_for_path(
        task,
        Path.join(dir, "cover/.hering-stage-*/reference_sources.json"),
        30_000
      )

    assert File.regular?(reference_manifest)
    File.write!(counter_path, modified_counter)

    {output, status} = Task.await(task, 120_000)

    assert status != 0, output
    assert output =~ "reference and worker source manifests differ"
    refute File.exists?(Path.join(dir, "cover/hering.json"))
  end

  test "source modification during the worker run publishes no combined report" do
    dir = new_project("separate_worker_source_mismatch")
    counter_path = Path.join(dir, "lib/hering_demo/counter.ex")
    original_counter = File.read!(counter_path)
    modified_counter = "# modified during the worker run\n" <> original_counter

    write!(dir, "test/worker_source_mutation_test.exs", """
    defmodule HeringDemo.WorkerSourceMutationTest do
      use ExUnit.Case, async: false

      test "persists a source modification during the worker run" do
        counter_file = Path.join(File.cwd!(), "stream_run_counter.txt")

        run_number =
          case File.read(counter_file) do
            {:ok, value} -> value |> String.trim() |> String.to_integer() |> Kernel.+(1)
            _ -> 1
          end

        File.write!(counter_file, Integer.to_string(run_number))

        if run_number == 2 do
          File.write!(
            Path.join(File.cwd!(), "lib/hering_demo/counter.ex"),
            #{inspect(modified_counter)}
          )
        end

        assert HeringDemo.Counter.classify(1) == :positive
      end
    end
    """)

    {output, status} = mix(dir, ["hering"], env: [{"MIX_ENV", "test"}])

    assert status != 0, output
    assert output =~ "source manifest"
    refute File.exists?(Path.join(dir, "cover/hering.json"))
  end

  test "failing test suite exits non-zero but still writes the report" do
    dir = new_project("failing", failing: true)

    {output, status} = mix(dir, ["hering"])

    assert status != 0
    assert output =~ "Failed: 1 test" or output =~ "4 tests, 1 failure"
    assert output =~ "Hering coverage report: cover/hering.json"

    report = report!(dir)
    assert Enum.any?(report["sites"], &(&1["kind"] == "function" and &1["hits"] > 0))
  end

  test "in-process adapter failure does not leave a previous report" do
    dir = new_project("adapter_entry_failure")

    {_compile_output, 0} = mix(dir, ["compile"], env: [{"MIX_ENV", "test"}])

    {output, 0} = mix(dir, ["test", "--cover"], env: [{"MIX_ENV", "test"}])
    assert output =~ "Hering coverage report: cover/hering.json"
    previous = assert_valid_report!(dir)

    write!(dir, "lib/hering_demo/invalid_fixture.ex", """
    defmodule HeringDemo.InvalidFixture do
      def broken(
    end
    """)

    {failure_output, failure_status} =
      mix_script(dir, """
      Application.ensure_all_started(:crypto)
      Hering.MixAdapter.start("_build/test/lib/hering_demo/ebin", [])
      """)

    assert failure_status != 0, "expected adapter-entry failure: #{failure_output}"
    assert failure_output =~ "Hering coverage adapter failed"
    assert failure_output =~ "invalid_fixture.ex"
    refute failure_output =~ "Compiling"

    refute File.exists?(Path.join(dir, "cover/hering.json"))

    File.rm!(Path.join(dir, "lib/hering_demo/invalid_fixture.ex"))

    {recovery_output, 0} = mix(dir, ["test", "--cover"], env: [{"MIX_ENV", "test"}])
    assert recovery_output =~ "Hering coverage report: cover/hering.json"

    fresh = assert_valid_report!(dir)
    assert fresh["files"] == previous["files"]
    assert File.exists?(Path.join(dir, "cover/hering.json"))
  end

  test "in-process adapter entry fails visibly when a stale report cannot be removed" do
    dir = new_project("adapter_remove_failure")
    {_compile_output, 0} = mix(dir, ["compile"], env: [{"MIX_ENV", "test"}])

    blocked_path = Path.join(dir, "cover/hering.json")
    File.mkdir_p!(blocked_path)

    {output, status} =
      mix_script(dir, """
      Hering.MixAdapter.start("_build/test/lib/hering_demo/ebin", [])
      """)

    assert status != 0
    assert output =~ "Hering coverage adapter failed"
    assert output =~ "stale_report_removal_failed"
    assert File.dir?(blocked_path)
  end

  test "in-process adapter finalization failure does not leave a previous report" do
    cases = [
      {"default", nil, [], "cover/hering.json"},
      {"configured", "custom_cover", [output: "custom_cover"], "custom_cover/hering.json"}
    ]

    for {label, coverage_output, adapter_opts, report_rel} <- cases do
      dir = new_project("adapter_finalize_#{label}", coverage_output: coverage_output)
      {_compile_output, 0} = mix(dir, ["compile"], env: [{"MIX_ENV", "test"}])

      {output, 0} = mix(dir, ["test", "--cover"], env: [{"MIX_ENV", "test"}])
      assert output =~ "Hering coverage report: #{report_rel}"
      previous = assert_valid_report!(dir, report_rel)

      unrelated_path = Path.join(dir, "other_output/hering.json")
      File.mkdir_p!(Path.dirname(unrelated_path))
      File.write!(unrelated_path, "unrelated-sentinel\n")

      {failure_output, failure_status} =
        mix_script(dir, """
        Application.ensure_all_started(:crypto)
        callback =
          Hering.MixAdapter.start("_build/test/lib/hering_demo/ebin", #{inspect(adapter_opts)})

        case Process.whereis(Hering.Runtime.Registry) do
          pid when is_pid(pid) -> Process.exit(pid, :kill)
          _ -> :ok
        end

        wait = fn wait ->
          if Process.whereis(Hering.Runtime.Registry) == nil do
            :ok
          else
            Process.sleep(10)
            wait.(wait)
          end
        end

        wait.(wait)
        callback.()
        """)

      assert failure_status != 0, "expected finalization failure: #{failure_output}"
      assert failure_output =~ "Hering runtime finalization failed"
      refute File.exists?(Path.join(dir, report_rel))
      assert File.read!(unrelated_path) == "unrelated-sentinel\n"

      {recovery_output, 0} = mix(dir, ["test", "--cover"], env: [{"MIX_ENV", "test"}])
      assert recovery_output =~ "Hering coverage report: #{report_rel}"

      fresh = assert_valid_report!(dir, report_rel)
      assert fresh["files"] == previous["files"]
      assert File.read!(unrelated_path) == "unrelated-sentinel\n"
    end
  end

  describe "MixAdapter finalization" do
    @wp24_source """
    defmodule HeringWP24AdapterFixture do
      def run(:stress) do
        tasks =
          for _ <- 1..20 do
            Task.async(fn ->
              for _ <- 1..1000, do: step()
            end)
          end

        Enum.each(tasks, &Task.await(&1, 30_000))
        :stress_done
      end

      def run(:simple), do: :simple_done

      def step do
        :ok
      end
    end
    """

    defp adapter_state(token, source) do
      file = "test/fixtures/wp24_adapter.ex"
      {:ok, instrumented} = Hering.Instrumenter.instrument(source, file, token)

      compiled =
        instrumented.ast
        |> Hering.Instrumenter.to_compilable()
        |> Code.compile_quoted(file)

      modules = Enum.map(compiled, fn {module, _binary} -> module end)
      on_exit(fn -> Enum.each(modules, &cleanup_module/1) end)

      ids =
        instrumented.sites
        |> Enum.reject(&(&1["kind"] == "line"))
        |> Enum.map(& &1["id"])

      {:ok, run} = Hering.Runtime.start(ids, token: token)

      state = %{
        run: run,
        modules: modules,
        sites: instrumented.sites,
        unsupported: instrumented.unsupported,
        files: [Hering.Report.file(file, source)],
        excluded: []
      }

      {state, modules}
    end

    defp cleanup_module(module) do
      _ = :code.purge(module)
      _ = :code.delete(module)
      _ = :code.purge(module)
      :ok
    end

    defp out_dir(name) do
      dir =
        Path.join(System.tmp_dir!(), "hering_wp24_#{name}_#{System.unique_integer([:positive])}")

      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf!(dir) end)
      dir
    end

    test "finish_project finalizes once with exact joined counts and rejects a second finalization" do
      token = "wp24-adapter-#{System.unique_integer([:positive])}"
      {state, [module]} = adapter_state(token, @wp24_source)
      out = out_dir("once")

      assert apply(module, :run, [:stress]) == :stress_done

      assert {:ok, report, path} =
               Hering.MixAdapter.finish_project(state, output: out, announce: false)

      assert path == Path.join(out, "hering.json")
      assert Hering.Report.validate!(report) == report

      function_hits =
        Map.new(
          Enum.filter(report["sites"], &(&1["kind"] == "function")),
          &{&1["line"], &1["hits"]}
        )

      assert function_hits[16] == 20_000

      assert Enum.map(
               Enum.filter(report["sites"], &(&1["kind"] == "line" and &1["line"] == 17)),
               & &1["hits"]
             ) == [20_000]

      assert Enum.map(
               Enum.filter(report["sites"], &(&1["kind"] == "statement" and &1["line"] == 17)),
               & &1["hits"]
             ) == [20_000]

      assert path |> File.read!() |> JSON.decode!() == report
      refute :code.is_loaded(module)

      assert_raise Mix.Error, ~r/finaliz/i, fn ->
        Hering.MixAdapter.finish_project(state, output: out, announce: false)
      end
    end

    test "finish_project does not claim reference line complete without explicit evidence" do
      file = "test/fixtures/wp24_adapter.ex"

      line_sites = [
        %{
          "id" => Hering.Site.id("line", file, 1, 1, nil),
          "file" => file,
          "line" => 1,
          "column" => 1,
          "kind" => "line",
          "outcome" => nil,
          "hits" => 0
        }
      ]

      token = "wp24-adapter-reference-unknown-#{System.unique_integer([:positive])}"
      {state, [module]} = adapter_state(token, @wp24_source)
      out = out_dir("reference_unknown")

      assert apply(module, :run, [:simple]) == :simple_done

      assert {:ok, report, _path} =
               Hering.MixAdapter.finish_project(state,
                 output: out,
                 announce: false,
                 line_sites: line_sites
               )

      assert report["completeness"]["line"] == "unknown"

      token = "wp24-adapter-reference-complete-#{System.unique_integer([:positive])}"
      {state, [module]} = adapter_state(token, @wp24_source)
      out = out_dir("reference_complete")

      assert apply(module, :run, [:simple]) == :simple_done

      assert {:ok, report, _path} =
               Hering.MixAdapter.finish_project(state,
                 output: out,
                 announce: false,
                 line_sites: line_sites,
                 line_completeness: "complete",
                 instrumentation:
                   Hering.Report.instrumentation_identity(:separate_cover_reference)
               )

      assert report["completeness"]["line"] == "complete"
    end

    test "finish_project refuses to publish on invalidated evidence" do
      token = "wp24-adapter-invalid-#{System.unique_integer([:positive])}"
      {state, [module]} = adapter_state(token, @wp24_source)
      out = out_dir("invalid")
      assert apply(module, :run, [:simple]) == :simple_done
      assert :ok = Hering.Runtime.record(token, "missing-site")

      assert_raise Mix.Error, ~r/finaliz/i, fn ->
        Hering.MixAdapter.finish_project(state, output: out, announce: false)
      end

      refute File.exists?(Path.join(out, "hering.json"))
    end
  end
end
