defmodule Hering.CompilerLifecycleTest do
  use ExUnit.Case, async: false

  @moduletag :integration
  @moduletag timeout: 240_000

  alias Hering.Report

  defp hering_root, do: File.cwd!()

  defp write!(dir, rel, content) do
    path = Path.join(dir, rel)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, content)
  end

  defp sha256(content), do: Base.encode16(:crypto.hash(:sha256, content), case: :lower)

  defp project_module(name) do
    "HeringLifecycle#{String.replace(name, ~r/[^A-Za-z0-9]/, "")}.MixProject"
  end

  defp new_project(name, files, opts \\ []) do
    dir =
      Path.join(
        System.tmp_dir!(),
        "hering_lifecycle_#{name}_#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    app = "hering_lifecycle_#{String.replace(name, ~r/[^A-Za-z0-9]/, "_")}"
    module = project_module(name)
    extra_deps = Keyword.get(opts, :deps, "")
    extra_config = Keyword.get(opts, :config, "")

    deps =
      [{:hering, path: hering_root()} | extra_deps_list(extra_deps)]
      |> Enum.map(&inspect/1)
      |> Enum.join(", ")

    mix_exs = """
    defmodule #{module} do
      use Mix.Project

      def project do
        [
          app: :#{app},
          version: "0.1.0",
          elixir: "~> 1.18",
          start_permanent: false,
          deps: [#{deps}],
          test_coverage: [tool: Hering.MixAdapter]#{extra_config}
        ]
      end

      def application, do: [extra_applications: [:logger]]
    end
    """

    write!(dir, "mix.exs", mix_exs)
    write!(dir, "test/test_helper.exs", "ExUnit.start()\n")
    Enum.each(files, fn {rel, content} -> write!(dir, rel, content) end)
    {dir, app}
  end

  defp new_dependency(name) do
    dir =
      Path.join(
        System.tmp_dir!(),
        "hering_lifecycle_dep_#{name}_#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    app = "hering_lifecycle_dep_#{name}"

    write!(dir, "mix.exs", """
    defmodule HeringLifecycleDep#{String.capitalize(name)}.MixProject do
      use Mix.Project

      def project do
        [app: :#{app}, version: "0.1.0", elixir: "~> 1.18"]
      end

      def application, do: []
    end
    """)

    write!(dir, "lib/dep.ex", """
    defmodule HeringLifecycleDep#{String.capitalize(name)} do
      def value, do: :from_dependency
    end
    """)

    dir
  end

  defp extra_deps_list(""), do: []

  defp extra_deps_list(expr) do
    {value, _binding} = Code.eval_string("[" <> expr <> "]")
    value
  end

  defp run(dir, cmd, args, env \\ []) do
    System.cmd(cmd, args, cd: dir, stderr_to_stdout: true, env: env)
  end

  defp report_path(dir), do: Path.join(dir, "cover/hering.json")

  defp read_report!(dir) do
    report = report_path(dir) |> File.read!() |> JSON.decode!()
    assert report["schema_version"] == 1
    assert is_map(report["completeness"])
    assert Report.validate!(report) == report
    report
  end

  defp write_stale_report!(dir) do
    path = report_path(dir)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, JSON.encode!(%{"stale" => true}) <> "\n")
    path
  end

  defp file_paths(report), do: Enum.map(report["files"], & &1["path"]) |> Enum.sort()

  defp inventory_sites(report) do
    report["sites"]
    |> Enum.map(&Map.drop(&1, ["hits"]))
    |> Enum.sort_by(&{&1["file"], &1["kind"], &1["line"], &1["column"], &1["id"]})
  end

  defp clean_project_build(dir) do
    File.rm_rf!(Path.join(dir, "_build"))
    File.rm_rf!(Path.join(dir, "deps"))
    File.rm_rf!(Path.join(dir, "cover"))
  end

  defp lifecycle_files do
    a_user = """
    defmodule Hering.Lifecycle.User do
      require Hering.Lifecycle.ZTypes.Macros

      @before_compile Hering.Lifecycle.ZTypes.Hook

      def macro_value(input), do: Hering.Lifecycle.ZTypes.Macros.twice(input)
      def struct_value, do: %Hering.Lifecycle.ZTypes.Struct{name: "ok", count: 2}

      def protocol_value do
        Hering.Lifecycle.ZTypes.Protocol.describe(%Hering.Lifecycle.ZTypes.Struct{name: "p", count: 1})
      end

      def env_file, do: __ENV__.file
      def dir, do: __DIR__
    end
    """

    a_impl = """
    defimpl Hering.Lifecycle.ZTypes.Protocol, for: Hering.Lifecycle.ZTypes.Struct do
      def describe(item), do: "impl:" <> item.name <> ":" <> Integer.to_string(item.count)
    end
    """

    m_effect = """
    defmodule Hering.Lifecycle.SideEffect do
      File.write!(Path.join(File.cwd!(), "compile_effect.log"), "compiled\\n", [:append])
      def marker, do: :compiled
    end
    """

    z_types = """
    defmodule Hering.Lifecycle.ZTypes.Macros do
      defmacro twice(value), do: quote(do: unquote(value) * 2)
    end

    defmodule Hering.Lifecycle.ZTypes.Struct do
      defstruct [:name, :count]
      def label(%__MODULE__{name: name}), do: name
    end

    defprotocol Hering.Lifecycle.ZTypes.Protocol do
      def describe(value)
    end

    defmodule Hering.Lifecycle.ZTypes.Hook do
      defmacro __before_compile__(_env) do
        File.write!(Path.join(File.cwd!(), "hook_effect.log"), "hooked\\n", [:append])

        quote do
          def hooked, do: :from_hook
        end
      end
    end
    """

    user_test = """
    defmodule HeringLifecycleUserTest do
      use ExUnit.Case, async: true

      test "compile-time dependencies and callbacks match baseline" do
        assert Hering.Lifecycle.User.macro_value(21) == 42
        assert %Hering.Lifecycle.ZTypes.Struct{name: "ok", count: 2} = Hering.Lifecycle.User.struct_value()
        assert Hering.Lifecycle.ZTypes.Struct.label(Hering.Lifecycle.User.struct_value()) == "ok"
        assert Hering.Lifecycle.User.protocol_value() == "impl:p:1"
        assert Hering.Lifecycle.User.hooked() == :from_hook
        assert Hering.Lifecycle.SideEffect.marker() == :compiled
        assert Hering.Lifecycle.User.env_file() == Path.expand("lib/a_user.ex")
        assert Hering.Lifecycle.User.dir() == Path.expand("lib")
      end
    end
    """

    [
      {"lib/a_user.ex", a_user},
      {"lib/a_impl.ex", a_impl},
      {"lib/m_effect.ex", m_effect},
      {"lib/z_types.ex", z_types},
      {"test/user_test.exs", user_test},
      {"test/dep_test.exs",
       """
       defmodule HeringLifecycleDepTest do
         use ExUnit.Case, async: true

         test "dependency module works but is excluded from coverage" do
           assert HeringLifecycleDepLocal.value() == :from_dependency
         end
       end
       """}
    ]
  end

  test "reverse alphabetical macros, structs, hooks, protocols and dependencies have baseline parity" do
    dep_dir = new_dependency("local")
    files = lifecycle_files()

    {dir, _app} =
      new_project("reverse", files,
        deps: "{:hering_lifecycle_dep_local, path: #{inspect(dep_dir)}}"
      )

    # Baseline from a clean build.
    clean_project_build(dir)
    {baseline_out, baseline_status} = run(dir, "mix", ["test"])
    assert baseline_status == 0, baseline_out
    baseline_effect = File.read!(Path.join(dir, "compile_effect.log"))
    baseline_hook = File.read!(Path.join(dir, "hook_effect.log"))

    # Instrumented run from a clean build; start side-effect logs fresh so
    # each build's compile-time effects are compared exactly once.
    File.rm!(Path.join(dir, "compile_effect.log"))
    File.rm!(Path.join(dir, "hook_effect.log"))
    clean_project_build(dir)
    {out, status} = run(dir, "mix", ["hering"])
    assert status == 0, out
    # Owner-approved WP40.3 uses two isolated executions (reference :cover
    # baseline and Hering worker), so each clean build records its compile-time
    # side effect once and the log contains both isolated builds.
    assert File.read!(Path.join(dir, "compile_effect.log")) == baseline_effect <> baseline_effect
    assert File.read!(Path.join(dir, "hook_effect.log")) == baseline_hook <> baseline_hook
    assert length(String.split(String.trim(baseline_effect), "\n")) == 1
    assert length(String.split(String.trim(baseline_hook), "\n")) == 1

    report = read_report!(dir)

    assert file_paths(report) == [
             "lib/a_impl.ex",
             "lib/a_user.ex",
             "lib/m_effect.ex",
             "lib/z_types.ex"
           ]

    refute Enum.any?(file_paths(report), &String.contains?(&1, "dep"))

    for {rel, content} <- files, String.starts_with?(rel, "lib/") do
      assert Enum.any?(report["files"], fn file ->
               file["path"] == rel and file["sha256"] == sha256(content)
             end)
    end

    assert Enum.any?(report["sites"], &(&1["file"] == "lib/z_types.ex"))
    assert Enum.any?(report["sites"], &(&1["file"] == "lib/a_user.ex" and &1["hits"] > 0))
  end

  test "inline multiple modules and custom elixirc_paths are compiled once with original hashes" do
    src_a = """
    defmodule Hering.Custom.A do
      def a, do: Hering.Custom.B.b() + 1
      def env_file, do: __ENV__.file
    end
    """

    src_b = """
    defmodule Hering.Custom.B do
      def b, do: 41
    end

    defmodule Hering.Custom.C do
      def c, do: :c
    end
    """

    files = [
      {"src/a.ex", src_a},
      {"src/b.ex", src_b},
      {"lib/not_compiled.ex",
       "defmodule Hering.Custom.Unused do\n  raise \"must not compile\"\nend\n"},
      {"test/custom_test.exs",
       """
       defmodule HeringCustomTest do
         use ExUnit.Case, async: true

         test "custom sources compile" do
           assert Hering.Custom.A.a() == 42
           assert Hering.Custom.C.c() == :c
           assert Hering.Custom.A.env_file() == Path.expand("src/a.ex")
         end
       end
       """}
    ]

    {dir, _app} = new_project("custom_paths", files, config: ",\n    elixirc_paths: [\"src\"]")
    {out, status} = run(dir, "mix", ["hering"])
    assert status == 0, out

    report = read_report!(dir)
    assert file_paths(report) == ["src/a.ex", "src/b.ex"]

    for {rel, content} <- files, String.starts_with?(rel, "src/") do
      assert Enum.any?(report["files"], fn file ->
               file["path"] == rel and file["sha256"] == sha256(content)
             end)
    end
  end

  test "compile failure removes stale output and a corrected clean build recovers" do
    good = """
    defmodule Hering.Fail.Good do
      def value, do: :ok
    end
    """

    files = [
      {"lib/good.ex", good},
      {"lib/bad.ex", "defmodule Hering.Fail.Bad do\n  def broken( do\nend\n"},
      {"test/good_test.exs",
       """
       defmodule HeringFailTest do
         use ExUnit.Case, async: true

         test "good" do
           assert Hering.Fail.Good.value() == :ok
         end
       end
       """}
    ]

    {dir, _app} = new_project("failure", files)
    write_stale_report!(dir)
    {out, status} = run(dir, "mix", ["hering"])
    assert status != 0, out
    refute File.exists?(report_path(dir))

    # Fix the source and rebuild from a clean isolated build.
    File.rm!(Path.join(dir, "lib/bad.ex"))
    File.write!(Path.join(dir, "lib/good.ex"), good)
    clean_project_build(dir)
    {out2, status2} = run(dir, "mix", ["hering"])
    assert status2 == 0, out2
    read_report!(dir)
  end

  test "clean repeated builds yield the same source inventory" do
    files = [
      {"lib/counter.ex",
       """
       defmodule Hering.Repeat.Counter do
         def classify(n), do: if(n > 0, do: :pos, else: :neg)
       end
       """},
      {"test/counter_test.exs",
       """
       defmodule HeringRepeatTest do
         use ExUnit.Case, async: true

         test "both" do
           assert Hering.Repeat.Counter.classify(2) == :pos
           assert Hering.Repeat.Counter.classify(-1) == :neg
         end
       end
       """}
    ]

    {dir, _app} = new_project("repeat", files)

    clean_project_build(dir)
    {out1, status1} = run(dir, "mix", ["hering"])
    assert status1 == 0, out1
    report1 = read_report!(dir)

    clean_project_build(dir)
    {out2, status2} = run(dir, "mix", ["hering"])
    assert status2 == 0, out2
    report2 = read_report!(dir)

    assert report1["files"] == report2["files"]
    assert inventory_sites(report1) == inventory_sites(report2)
    assert report1["summary"] == report2["summary"]
  end

  test "precompiled project keeps Application.app_dir anchored to the real test build" do
    files = [
      {"lib/value.ex",
       """
       defmodule HeringLifecycleAppDir.Value do
         def path, do: Application.app_dir(:hering_lifecycle_appdir)
       end
       """},
      {"test/app_dir_test.exs",
       """
       defmodule HeringLifecycleAppDirTest do
         use ExUnit.Case, async: false

         setup do
           app_dir = Application.app_dir(:hering_lifecycle_appdir)
           fixture = Path.join(app_dir, "fixture-#{System.unique_integer([:positive])}")
           File.touch!(fixture)
           on_exit(fn -> File.rm(fixture) end)
           {:ok, app_dir: app_dir, fixture: fixture}
         end

         test "app dir points at the real project build, not the worker copy", ctx do
           assert HeringLifecycleAppDir.Value.path() == ctx.app_dir
           assert String.ends_with?(ctx.app_dir, "/lib/hering_lifecycle_appdir")
           refute String.contains?(ctx.app_dir, "hering-worker-")
           assert Path.dirname(ctx.fixture) == ctx.app_dir
           assert File.exists?(ctx.fixture)
         end
       end
       """}
    ]

    {dir, _app} = new_project("appdir", files)
    clean_project_build(dir)

    {baseline_out, baseline_status} = run(dir, "mix", ["test"])
    assert baseline_status == 0, baseline_out

    build_root =
      case System.get_env("MIX_BUILD_PATH") do
        path when is_binary(path) and path != "" -> Path.expand(path)
        _ -> Path.join(dir, "_build/test")
      end

    assert File.dir?(Path.join(build_root, "lib/hering_lifecycle_appdir"))

    # Warm build remains present for the instrumented worker; the build copy
    # must not change Application.app_dir semantics.
    File.rm_rf!(Path.join(dir, "cover"))
    {out, status} = run(dir, "mix", ["hering"])
    assert status == 0, out
    read_report!(dir)
  end
end
