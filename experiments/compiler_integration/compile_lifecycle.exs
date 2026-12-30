# Standalone compile lifecycle differential (WP26).
# Creates a temporary Mix project with reverse-alphabetical macro/struct/hook
# dependencies and compile-time side effects, runs a clean baseline `mix test`
# and a clean `mix hering` in separate disposable project builds, and records
# compile-time side-effect counts, values and the published report metadata.

Code.require_file(Path.join(__DIR__, "runner_lib.exs"))

out_path =
  case System.argv() do
    [path] -> path
    _ -> System.get_env("HERING_SPIKE_OUT")
  end

root = HeringSpike.Runner.root()
dir = Path.join(System.tmp_dir!(), "hering_spike_lifecycle_#{System.unique_integer([:positive])}")
File.mkdir_p!(dir)

try do
  write = fn rel, content ->
    path = Path.join(dir, rel)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, content)
  end

  mix_exs = """
  defmodule SpikeLifecycleProject.MixProject do
    use Mix.Project

    def project do
      [
        app: :spike_lifecycle,
        version: "0.1.0",
        elixir: "~> 1.18",
        start_permanent: false,
        deps: [{:hering, path: #{inspect(root)}}],
        test_coverage: [tool: Hering.MixAdapter]
      ]
    end

    def application, do: [extra_applications: [:logger]]
  end
  """

  write.("mix.exs", mix_exs)
  write.("test/test_helper.exs", "ExUnit.start()\n")

  write.(
    "lib/a_user.ex",
    """
    defmodule SpikeLifecycle.User do
      require SpikeLifecycle.ZTypes.Macros
      @before_compile SpikeLifecycle.ZTypes.Hook

      def macro_value(input), do: SpikeLifecycle.ZTypes.Macros.twice(input)
      def struct_value, do: %SpikeLifecycle.ZTypes.Struct{name: "ok", count: 2}
      def protocol_value, do: SpikeLifecycle.ZTypes.Protocol.describe(%SpikeLifecycle.ZTypes.Struct{name: "p", count: 1})
      def env_file, do: __ENV__.file
    end
    """
  )

  write.(
    "lib/m_effect.ex",
    """
    defmodule SpikeLifecycle.SideEffect do
      File.write!(Path.join(File.cwd!(), "compile_effect.log"), "compiled\\n", [:append])
      def marker, do: :compiled
    end
    """
  )

  write.(
    "lib/z_types.ex",
    """
    defmodule SpikeLifecycle.ZTypes.Macros do
      defmacro twice(value), do: quote(do: unquote(value) * 2)
    end

    defmodule SpikeLifecycle.ZTypes.Struct do
      defstruct [:name, :count]
      def label(%__MODULE__{name: name}), do: name
    end

    defprotocol SpikeLifecycle.ZTypes.Protocol do
      def describe(value)
    end

    defmodule SpikeLifecycle.ZTypes.Hook do
      defmacro __before_compile__(_env) do
        File.write!(Path.join(File.cwd!(), "hook_effect.log"), "hooked\\n", [:append])

        quote do
          def hooked, do: :from_hook
        end
      end
    end
    """
  )

  write.(
    "lib/a_impl.ex",
    """
    defimpl SpikeLifecycle.ZTypes.Protocol, for: SpikeLifecycle.ZTypes.Struct do
      def describe(item), do: "impl:" <> item.name <> ":" <> Integer.to_string(item.count)
    end
    """
  )

  write.(
    "test/user_test.exs",
    """
    defmodule SpikeLifecycleTest do
      use ExUnit.Case, async: true

      test "reverse-order dependencies and compile effects" do
        assert SpikeLifecycle.User.macro_value(21) == 42
        assert %SpikeLifecycle.ZTypes.Struct{name: "ok", count: 2} = SpikeLifecycle.User.struct_value()
        assert SpikeLifecycle.ZTypes.Struct.label(SpikeLifecycle.User.struct_value()) == "ok"
        assert SpikeLifecycle.User.protocol_value() == "impl:p:1"
        assert SpikeLifecycle.User.hooked() == :from_hook
        assert SpikeLifecycle.SideEffect.marker() == :compiled
        assert SpikeLifecycle.User.env_file() == Path.expand("lib/a_user.ex")
      end
    end
    """
  )

  run = fn args ->
    env = [{"MIX_ENV", nil}, {"MIX_BUILD_PATH", nil}]

    System.cmd("mix", args,
      cd: dir,
      env: env,
      stderr_to_stdout: true
    )
  end

  clean = fn ->
    File.rm_rf!(Path.join(dir, "_build"))
    File.rm_rf!(Path.join(dir, "deps"))
    File.rm_rf!(Path.join(dir, "cover"))
    File.rm(Path.join(dir, "compile_effect.log"))
    File.rm(Path.join(dir, "hook_effect.log"))
  end

  read_logs = fn ->
    compile_log =
      case File.read(Path.join(dir, "compile_effect.log")) do
        {:ok, content} -> content
        _ -> ""
      end

    hook_log =
      case File.read(Path.join(dir, "hook_effect.log")) do
        {:ok, content} -> content
        _ -> ""
      end

    %{
      compile_lines: compile_log |> String.split("\n", trim: true),
      hook_lines: hook_log |> String.split("\n", trim: true)
    }
  end

  clean.()
  {baseline_output, baseline_status} = run.(["test"])
  baseline_logs = read_logs.()

  clean.()
  {hering_output, hering_status} = run.(["hering"])
  hering_logs = read_logs.()

  report_path = Path.join(dir, "cover/hering.json")

  report_summary =
    if File.exists?(report_path) do
      report = report_path |> File.read!() |> JSON.decode!()

      %{
        exists: true,
        schema_version: report["schema_version"],
        files: Enum.map(report["files"], & &1["path"]) |> Enum.sort(),
        site_count: length(report["sites"]),
        unsupported_count: length(report["unsupported"]),
        completeness: report["completeness"],
        summary: report["summary"]
      }
    else
      %{exists: false}
    end

  checks = %{
    baseline_exit_zero: baseline_status == 0,
    hering_exit_zero: hering_status == 0,
    compile_effect_once:
      baseline_logs.compile_lines == ["compiled"] and hering_logs.compile_lines == ["compiled"],
    hook_effect_once:
      baseline_logs.hook_lines == ["hooked"] and hering_logs.hook_lines == ["hooked"],
    compile_effect_logs_equal: baseline_logs == hering_logs,
    report_published: report_summary.exists,
    report_schema_v1: report_summary[:schema_version] == 1,
    report_files: report_summary[:files]
  }

  report = %{
    runtime: %{
      elixir: System.version(),
      otp_release: System.otp_release(),
      erts: to_string(:erlang.system_info(:version))
    },
    commands: %{
      baseline: "mix test",
      instrumented: "mix hering"
    },
    baseline: %{
      exit_status: baseline_status,
      logs: baseline_logs,
      output: String.slice(baseline_output, -4000, 4000)
    },
    instrumented: %{
      exit_status: hering_status,
      logs: hering_logs,
      output: String.slice(hering_output, -4000, 4000)
    },
    report: report_summary,
    checks: checks,
    ok: Enum.all?([
      checks.baseline_exit_zero,
      checks.hering_exit_zero,
      checks.compile_effect_once,
      checks.hook_effect_once,
      checks.compile_effect_logs_equal,
      checks.report_published,
      checks.report_schema_v1
    ])
  }

  json = report |> HeringSpike.JsonSafe.convert() |> JSON.encode!()

  if out_path do
    File.mkdir_p!(Path.dirname(out_path))
    File.write!(out_path, json <> "\n")
  end

  IO.puts(JSON.encode!(HeringSpike.JsonSafe.convert(Map.take(checks, [:baseline_exit_zero, :hering_exit_zero, :compile_effect_once, :hook_effect_once, :report_published]))))

  unless report.ok do
    IO.puts("lifecycle check failed")
    System.halt(1)
  end
after
  File.rm_rf!(dir)
end
