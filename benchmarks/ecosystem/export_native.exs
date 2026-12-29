# Exports Erlang :cover line call counts from a .coverdata file into canonical
# JSON keyed by project-relative source path and line number.
#
# Usage: elixir export_native.exs COVERDATA OUT_JSON PROJECT_ROOT

[coverdata, out_path, project_root] = System.argv()
project_root = Path.expand(project_root)

{:ok, _} = :cover.start()
:ok = :cover.import(String.to_charlist(coverdata))
modules = :cover.imported_modules()

beam_files =
  Path.wildcard(Path.join([project_root, "_build/test/lib/*/ebin/*.beam"]))

beam_index =
  Enum.reduce(beam_files, %{}, fn path, acc ->
    case :beam_lib.chunks(String.to_charlist(Path.expand(path)), [:compile_info]) do
      {:ok, {module, [{:compile_info, info}]}} ->
        source = Keyword.get(info, :source)

        relative =
          if is_list(source) do
            source = List.to_string(source)
            expanded = Path.expand(source, project_root)
            if String.starts_with?(expanded, project_root <> "/"), do: Path.relative_to(expanded, project_root), else: nil
          else
            nil
          end

        if relative && File.regular?(Path.join(project_root, relative)) do
          Map.put(acc, module, relative)
        else
          acc
        end

      _ ->
        acc
    end
  end)

module_beam_index =
  Enum.reduce(beam_files, %{}, fn path, acc ->
    case :beam_lib.chunks(String.to_charlist(Path.expand(path)), [:compile_info]) do
      {:ok, {module, _}} -> Map.put(acc, module, path)
      _ -> acc
    end
  end)

{files, errors, unmapped} =
  Enum.reduce(modules, {%{}, [], []}, fn module, {files_acc, errors, unmapped} ->
    relative =
      Map.get(beam_index, module) ||
        case Map.get(module_beam_index, module) do
          nil -> nil
          _beam -> nil
        end

    if is_nil(relative) do
      {files_acc, errors, [inspect(module) | unmapped]}
    else
      case :cover.analyse(module, :calls, :line) do
        {:ok, items} ->
          lines =
            Enum.reduce(items, %{}, fn
              {{^module, line}, calls}, acc when is_integer(line) and line > 0 and is_integer(calls) ->
                Map.update(acc, Integer.to_string(line), calls, &(&1 + calls))

              _, acc ->
                acc
            end)

          files_acc =
            Map.update(files_acc, relative, lines, fn existing ->
              Map.merge(existing, lines, fn _line, a, b -> a + b end)
            end)

          {files_acc, errors, unmapped}

        {:error, reason} ->
          {files_acc, ["#{inspect(module)}: #{inspect(reason)}" | errors], unmapped}
      end
    end
  end)

payload = %{
  "schema_version" => 1,
  "tool" => "erlang_cover",
  "coverdata" => Path.basename(coverdata),
  "modules_count" => length(modules),
  "files" => files,
  "errors" => Enum.sort(errors),
  "unmapped_modules" => Enum.sort(unmapped)
}

File.mkdir_p!(Path.dirname(out_path))
File.write!(out_path, JSON.encode!(payload) <> "\n")
IO.puts("native_cover files=#{map_size(files)} modules=#{length(modules)} unmapped=#{length(unmapped)}")
