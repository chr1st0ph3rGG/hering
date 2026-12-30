ExUnit.start()

defmodule LineFixtureNativeDump do
  def normalize(value) when is_tuple(value), do: value |> Tuple.to_list() |> Enum.map(&normalize/1)
  def normalize(value) when is_list(value), do: Enum.map(value, &normalize/1)

  def normalize(value) when is_map(value) do
    Map.new(value, fn {key, item} -> {to_string(key), normalize(item)} end)
  end

  def normalize(value) when is_boolean(value) or is_nil(value) or is_binary(value), do: value
  def normalize(value) when is_atom(value), do: Atom.to_string(value)
  def normalize(value), do: value

  def safe(fun) do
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

  def count_executable_lines(term) do
    case term do
      {:executable_line, _line, _index} ->
        1

      tuple when is_tuple(tuple) ->
        tuple |> Tuple.to_list() |> Enum.map(&count_executable_lines/1) |> Enum.sum()

      list when is_list(list) ->
        list |> Enum.map(&count_executable_lines/1) |> Enum.sum()

      _other ->
        0
    end
  end

  def module_dump(module, dump_dir) do
    if :code.is_loaded(module) do
      beam_path = :code.which(module)
      beam_data =
        case :code.get_object_code(module) do
          {^module, binary, _filename} -> binary
          _ -> nil
        end

      markers =
        cond do
          is_binary(beam_data) ->
            beam_dir = Path.join(dump_dir, "beams")
            File.mkdir_p!(beam_dir)
            path = Path.join(beam_dir, Atom.to_string(module) <> ".beam")
            File.write!(path, beam_data)

            case :beam_disasm.file(String.to_charlist(path)) do
              term -> count_executable_lines(term)
            end

          is_list(beam_path) and File.regular?(List.to_string(beam_path)) ->
            case :beam_disasm.file(beam_path) do
              term -> count_executable_lines(term)
            end

          true ->
            0
        end

      compile_options =
        case is_binary(beam_data) && :beam_lib.chunks(beam_data, [:compile_info]) do
          {:ok, {_module, [{:compile_info, info}]}} ->
            info
            |> Keyword.get(:options, [])
            |> Enum.map(&inspect/1)

          _other ->
            []
        end

      %{
        "module" => Atom.to_string(module),
        "beam_path" => if(is_list(beam_path), do: List.to_string(beam_path), else: inspect(beam_path)),
        "coverage_mode" => safe(fn -> :code.get_coverage_mode(module) end),
        "line_coverage" => safe(fn -> :code.get_coverage(:line, module) end),
        "function_coverage" => safe(fn -> :code.get_coverage(:function, module) end),
        "executable_line_instructions" => markers,
        "compile_options" => compile_options
      }
    else
      %{"module" => Atom.to_string(module), "loaded" => false}
    end
  end

  def dump(result) do
    dump_dir = Path.join(File.cwd!(), "native_dump")
    File.mkdir_p!(dump_dir)

    modules =
      Application.spec(:line_fixture_project, :modules) ||
        []

    entry = %{
      "run" => System.get_env("HERING_SPIKE_RUN") || "unlabeled",
      "elixir" => System.version(),
      "otp_release" => System.otp_release(),
      "erts" => :erlang.system_info(:version) |> to_string(),
      "coverage_support" => safe(fn -> :code.coverage_support() end),
      "global_coverage_mode" => safe(fn -> :code.get_coverage_mode() end),
      "erl_flags" => System.get_env("ERL_FLAGS"),
      "elixir_erl_options" => System.get_env("ELIXIR_ERL_OPTIONS"),
      "test_result" =>
        if(is_map(result),
          do: Map.new(result, fn {key, value} -> {to_string(key), normalize(value)} end),
          else: %{"inspect" => inspect(result)}
        ),
      "modules" => Enum.map(Enum.sort(modules), &module_dump(&1, dump_dir))
    }

    filename =
      "native_dump_" <>
        (System.get_env("HERING_SPIKE_RUN") || "unlabeled") <>
        "_" <> System.pid() <> "_" <> Integer.to_string(System.unique_integer([:positive])) <> ".json"

    File.write!(Path.join(dump_dir, filename), JSON.encode!(entry) <> "\n")
    :ok
  end
end

ExUnit.after_suite(&LineFixtureNativeDump.dump/1)
