# Exports Erlang :cover line call counts and coverage status from a .coverdata
# file into canonical JSON keyed by project-relative source path and line number.
# Raw per-module evidence is retained so the independent comparator can verify
# the file/line aggregation against the oracle and reject incomplete mappings.
#
# Usage: elixir export_native.exs COVERDATA OUT_JSON PROJECT_ROOT

defmodule BenchNativeExport do
  def parse_calls(items, module) do
    Enum.reduce_while(items, {:ok, %{}}, fn
      {{^module, line}, calls}, {:ok, acc}
      when is_integer(line) and is_integer(calls) and calls >= 0 ->
        if line > 0 do
          {:cont, {:ok, Map.put(acc, line, calls)}}
        else
          {:cont, {:ok, acc}}
        end

      {{^module, line}, _}, {:ok, acc} when is_integer(line) and line <= 0 ->
        {:cont, {:ok, acc}}

      other, _acc ->
        {:halt, {:error, "unexpected calls entry #{inspect(other)}"}}
    end)
  end

  def parse_coverage(items, module) do
    Enum.reduce_while(items, {:ok, %{}}, fn
      {{^module, line}, {covered, not_covered}}, {:ok, acc}
      when is_integer(line) and is_integer(covered) and is_integer(not_covered) ->
        cond do
          line <= 0 ->
            {:cont, {:ok, acc}}

          covered == 1 and not_covered == 0 ->
            {:cont, {:ok, Map.put(acc, line, true)}}

          covered == 0 and not_covered == 1 ->
            {:cont, {:ok, Map.put(acc, line, false)}}

          true ->
            {:halt,
             {:error,
              "unexpected coverage pair at line #{line}: #{inspect({covered, not_covered})}"}}
        end

      {{^module, line}, _}, {:ok, acc} when is_integer(line) and line <= 0 ->
        {:cont, {:ok, acc}}

      other, _acc ->
        {:halt, {:error, "unexpected coverage entry #{inspect(other)}"}}
    end)
  end

  def validate_module(calls, coverage) do
    if Enum.sort(Map.keys(calls)) != Enum.sort(Map.keys(coverage)) do
      {:error, "calls/coverage line sets differ"}
    else
      mismatch =
        Enum.find(Map.keys(calls), fn line ->
          Map.fetch!(coverage, line) != (Map.fetch!(calls, line) > 0)
        end)

      if is_nil(mismatch) do
        :ok
      else
        {:error,
         "coverage mismatch at line #{mismatch}: calls=#{Map.fetch!(calls, mismatch)} covered=#{Map.fetch!(coverage, mismatch)}"}
      end
    end
  end

  def stringify_lines(map) do
    map
    |> Enum.sort_by(fn {line, _value} -> line end)
    |> Map.new(fn {line, value} -> {Integer.to_string(line), value} end)
  end

  def stringify_by_file(files) do
    files
    |> Enum.sort_by(fn {path, _lines} -> path end)
    |> Map.new(fn {path, lines} -> {path, stringify_lines(lines)} end)
  end

  def merge_file_calls(acc, relative, lines) do
    Map.update(acc, relative, lines, fn existing ->
      Map.merge(existing, lines, fn _line, a, b -> a + b end)
    end)
  end

  def merge_file_coverage(acc, relative, coverage) do
    Map.update(acc, relative, coverage, fn existing ->
      Map.merge(existing, coverage, fn _line, a, b -> a or b end)
    end)
  end
end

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

{files, line_coverage, module_entries, errors, unmapped} =
  Enum.reduce(modules, {%{}, %{}, [], [], []}, fn module, {files_acc, cov_acc, entries, errors, unmapped} ->
    relative = Map.get(beam_index, module)

    if is_nil(relative) do
      {files_acc, cov_acc, entries, errors, [inspect(module) | unmapped]}
    else
      with {:ok, call_items} <- :cover.analyse(module, :calls, :line),
           {:ok, coverage_items} <- :cover.analyse(module, :coverage, :line),
           {:ok, calls} <- BenchNativeExport.parse_calls(call_items, module),
           {:ok, coverage} <- BenchNativeExport.parse_coverage(coverage_items, module),
           :ok <- BenchNativeExport.validate_module(calls, coverage) do
        entry = %{
          "module" => inspect(module),
          "file" => relative,
          "calls" => BenchNativeExport.stringify_lines(calls),
          "coverage" => BenchNativeExport.stringify_lines(coverage)
        }

        files_acc = BenchNativeExport.merge_file_calls(files_acc, relative, calls)
        cov_acc = BenchNativeExport.merge_file_coverage(cov_acc, relative, coverage)
        {files_acc, cov_acc, [entry | entries], errors, unmapped}
      else
        {:error, reason} ->
          {files_acc, cov_acc, entries, ["#{inspect(module)}: #{inspect(reason)}" | errors], unmapped}
      end
    end
  end)

payload = %{
  "schema_version" => 1,
  "tool" => "erlang_cover",
  "coverdata" => Path.basename(coverdata),
  "modules_count" => length(modules),
  "files" => BenchNativeExport.stringify_by_file(files),
  "line_coverage" => BenchNativeExport.stringify_by_file(line_coverage),
  "modules" => Enum.sort_by(module_entries, & &1["module"]),
  "errors" => Enum.sort(errors),
  "unmapped_modules" => Enum.sort(unmapped),
  "excluded_nonpositive_lines" => true
}

File.mkdir_p!(Path.dirname(out_path))
File.write!(out_path, JSON.encode!(payload) <> "\n")

IO.puts(
  "native_cover files=#{map_size(files)} modules=#{length(modules)} unmapped=#{length(unmapped)} errors=#{length(errors)}"
)
