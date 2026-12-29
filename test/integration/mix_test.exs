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
          test_coverage: [tool: Hering.MixAdapter]
        ]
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

      def both(a, b), do: a and b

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

  test "failing test suite exits non-zero but still writes the report" do
    dir = new_project("failing", failing: true)

    {output, status} = mix(dir, ["hering"])

    assert status != 0
    assert output =~ "Failed: 1 test" or output =~ "4 tests, 1 failure"
    assert output =~ "Hering coverage report: cover/hering.json"

    report = report!(dir)
    assert Enum.any?(report["sites"], &(&1["kind"] == "function" and &1["hits"] > 0))
  end
end
