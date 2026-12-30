# Public native line-coverage capability and boundary probe (WP40.2).
# Usage: elixir capability_probe.exs OUT_JSON

[out_path] = System.argv()

defmodule LineCapabilityProbe do
  def normalize(value) when is_tuple(value), do: value |> Tuple.to_list() |> Enum.map(&normalize/1)
  def normalize(value) when is_list(value), do: Enum.map(value, &normalize/1)
  def normalize(value) when is_map(value), do: Map.new(value, fn {k, v} -> {to_string(k), normalize(v)} end)
  def normalize(value) when is_boolean(value) or is_nil(value) or is_binary(value), do: value
  def normalize(value) when is_atom(value), do: Atom.to_string(value)
  def normalize(value), do: value

  def safe(fun) do
    try do
      case fun.() do
        {:ok, value} -> %{"ok" => normalize(value)}
        {:error, reason} -> %{"error" => inspect(reason)}
        value -> %{"value" => normalize(value)}
      end
    rescue
      exception -> %{"error" => Exception.message(exception), "error_type" => inspect(Map.get(exception, :__struct__))}
    catch
      kind, reason -> %{"error" => inspect({kind, reason})}
    end
  end

  def count_markers(term) do
    case term do
      {:executable_line, _line, _index} -> 1
      tuple when is_tuple(tuple) -> tuple |> Tuple.to_list() |> Enum.map(&count_markers/1) |> Enum.sum()
      list when is_list(list) -> list |> Enum.map(&count_markers/1) |> Enum.sum()
      _ -> 0
    end
  end

  def beam_info(path) do
    disasm =
      try do
        {:ok, term} = {:ok, :beam_disasm.file(String.to_charlist(path))}
        %{"executable_line_instructions" => count_markers(term)}
      rescue
        exception -> %{"error" => Exception.message(exception)}
      end

    compile_info =
      case :beam_lib.chunks(String.to_charlist(path), [:compile_info]) do
        {:ok, {_module, [{:compile_info, info}]}} ->
          info
          |> Keyword.get(:options, [])
          |> Enum.map(&inspect/1)

        other ->
          [inspect(other)]
      end

    Map.put(disasm, "compile_options", compile_info)
  end

  def write_source(dir, module_name, attribute) do
    path = Path.join(dir, "#{module_name}.ex")

    content = """
    defmodule #{module_name} do
      #{attribute}
      def f(x) do
        if x > 0 do
          :pos
        else
          :neg
        end
      end
      def unused(x), do: x
    end
    """

    File.write!(path, content)
    path
  end

  def elixir_variant(root, name, attribute) do
    dir = Path.join(root, name)
    out_dir = Path.join(dir, "beam")
    File.mkdir_p!(out_dir)
    source = write_source(dir, "Probe#{String.capitalize(name)}", attribute)

    {compile_output, compile_exit} =
      System.cmd("elixirc", [source, "-o", out_dir], stderr_to_stdout: true)

    module = String.to_atom("Elixir.Probe#{String.capitalize(name)}")
    beam = Path.join(out_dir, "Elixir.Probe#{String.capitalize(name)}.beam")

    compile_result = %{
      "compile_exit" => compile_exit,
      "compile_output" => compile_output,
      "beam_info" => if(File.regular?(beam), do: beam_info(beam), else: %{"error" => "no beam"})
    }

    true = :code.add_patha(String.to_charlist(out_dir))
    load_result = safe(fn -> :code.load_file(module) end)
    module_mode_before_call = safe(fn -> :code.get_coverage_mode(module) end)
    call_result = safe(fn -> module.f(1) end)
    line_result = safe(fn -> :code.get_coverage(:line, module) end)
    function_result = safe(fn -> :code.get_coverage(:function, module) end)
    reset_result = safe(fn -> :code.reset_coverage(module) end)
    line_after_reset = safe(fn -> :code.get_coverage(:line, module) end)

    %{
      "attribute" => attribute,
      "compile" => compile_result,
      "load" => load_result,
      "module_coverage_mode" => module_mode_before_call,
      "call_result" => call_result,
      "line_coverage" => line_result,
      "function_coverage" => function_result,
      "reset" => reset_result,
      "line_coverage_after_reset" => line_after_reset
    }
  end
end

root = Path.join(System.tmp_dir!(), "line_capability_probe_#{System.unique_integer([:positive])}")
File.mkdir_p!(root)

try do
  runtime = %{
    "elixir" => System.version(),
    "otp_release" => System.otp_release(),
    "erts" => :erlang.system_info(:version) |> to_string(),
    "system_arch" => :erlang.system_info(:system_architecture) |> List.to_string()
  }

  api = %{
    "coverage_support" => LineCapabilityProbe.safe(fn -> :code.coverage_support() end),
    "initial_global_mode" => LineCapabilityProbe.safe(fn -> :code.get_coverage_mode() end),
    "has_set_coverage_mode" => function_exported?(:code, :set_coverage_mode, 1),
    "has_get_coverage_mode" => function_exported?(:code, :get_coverage_mode, 0),
    "has_reset_coverage" => function_exported?(:code, :reset_coverage, 1),
    "has_get_coverage" => function_exported?(:code, :get_coverage, 2),
    "code_compiler_options" => LineCapabilityProbe.normalize(Code.compiler_options())
  }

  # Enable line counters before any measured modules are loaded/executed.
  previous_mode = LineCapabilityProbe.safe(fn -> :code.set_coverage_mode(:line_counters) end)
  global_mode = LineCapabilityProbe.safe(fn -> :code.get_coverage_mode() end)

  elixir_variants = %{
    "plain" => LineCapabilityProbe.elixir_variant(root, "plain", ""),
    "atom_line_coverage" => LineCapabilityProbe.elixir_variant(root, "atom_line_coverage", "@compile :line_coverage"),
    "tuple_line_coverage" => LineCapabilityProbe.elixir_variant(root, "tuple_line_coverage", "@compile {:line_coverage, true}")
  }

  # Erlang compiler positive control: same public OTP native coverage API.
  erl_dir = Path.join(root, "erlang")
  File.mkdir_p!(erl_dir)
  erl_source = Path.join(erl_dir, "native_probe.erl")
  File.write!(erl_source, """
  -module(native_probe).
  -export([f/1, unused/1]).
  f(X) ->
      case X > 0 of
          true -> pos;
          false -> neg
      end.
  unused(X) ->
      X.
  """)

  erl_unused_source = Path.join(erl_dir, "native_unused.erl")
  File.write!(erl_unused_source, """
  -module(native_unused).
  -export([never/1]).
  never(X) ->
      Y = X + 1,
      Y * 2.
  """)

  _ = :compile.file(String.to_charlist(erl_source), [{:outdir, String.to_charlist(erl_dir)}, :line_coverage, :debug_info])
  _ = :compile.file(String.to_charlist(erl_unused_source), [{:outdir, String.to_charlist(erl_dir)}, :line_coverage, :debug_info])
  true = :code.add_patha(String.to_charlist(erl_dir))

  erl_beam_info = LineCapabilityProbe.beam_info(Path.join(erl_dir, "native_probe.beam"))
  load_erl = LineCapabilityProbe.safe(fn -> :code.load_file(:native_probe) end)
  mode_erl = LineCapabilityProbe.safe(fn -> :code.get_coverage_mode(:native_probe) end)
  call_erl = LineCapabilityProbe.safe(fn -> :native_probe.f(1) end)
  line_erl_before = LineCapabilityProbe.safe(fn -> :code.get_coverage(:line, :native_probe) end)
  function_erl = LineCapabilityProbe.safe(fn -> :code.get_coverage(:function, :native_probe) end)
  reset_erl = LineCapabilityProbe.safe(fn -> :code.reset_coverage(:native_probe) end)
  line_erl_after_reset = LineCapabilityProbe.safe(fn -> :code.get_coverage(:line, :native_probe) end)

  # Module never called: executable inventory (including zero-hit lines) is still returned.
  load_unused = LineCapabilityProbe.safe(fn -> :code.load_file(:native_unused) end)
  mode_unused = LineCapabilityProbe.safe(fn -> :code.get_coverage_mode(:native_unused) end)
  line_unused_never_called = LineCapabilityProbe.safe(fn -> :code.get_coverage(:line, :native_unused) end)

  # Enable-after-load boundary: loading with mode none leaves coverage off.
  erl_late_source = Path.join(erl_dir, "native_late.erl")
  File.write!(erl_late_source, """
  -module(native_late).
  -export([f/1]).
  f(X) -> X + 1.
  """)
  _ = :code.set_coverage_mode(:none)
  _ = :compile.file(String.to_charlist(erl_late_source), [{:outdir, String.to_charlist(erl_dir)}, :line_coverage, :debug_info])
  load_late_none = LineCapabilityProbe.safe(fn -> :code.load_file(:native_late) end)
  _ = :code.set_coverage_mode(:line_counters)
  mode_late_after_set = LineCapabilityProbe.safe(fn -> :code.get_coverage_mode(:native_late) end)
  call_late = LineCapabilityProbe.safe(fn -> :native_late.f(1) end)
  line_late_after_set = LineCapabilityProbe.safe(fn -> :code.get_coverage(:line, :native_late) end)

  payload = %{
    "schema_version" => 1,
    "runtime" => runtime,
    "api" => api,
    "set_coverage_mode_result" => previous_mode,
    "global_mode_after_set" => global_mode,
    "elixir_variants" => elixir_variants,
    "erlang_positive_control" => %{
      "beam_info" => erl_beam_info,
      "load" => load_erl,
      "module_coverage_mode" => mode_erl,
      "call_result" => call_erl,
      "line_coverage_before_reset" => line_erl_before,
      "function_coverage_before_reset" => function_erl,
      "reset" => reset_erl,
      "line_coverage_after_reset" => line_erl_after_reset,
      "unused_module" => %{
        "load" => load_unused,
        "module_coverage_mode" => mode_unused,
        "line_coverage_never_called" => line_unused_never_called
      }
    },
    "enable_after_load_boundary" => %{
      "load_with_mode_none" => load_late_none,
      "module_mode_after_late_set" => mode_late_after_set,
      "call_result" => call_late,
      "line_coverage_after_late_set" => line_late_after_set
    }
  }

  File.write!(out_path, JSON.encode!(payload) <> "\n")
  IO.puts("capability_probe written to #{out_path}")
after
  File.rm_rf(root)
end
