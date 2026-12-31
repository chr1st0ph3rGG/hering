defmodule Hering.LineCoverage.Reference do
  @moduledoc """
  Reads line coverage directly from the original Mix `:cover` reference run's
  exported coverdata. Used only by the `mix hering` controller; never in the
  Hering worker detection of the four other metrics.
  """

  alias Hering.Site

  @spec evidence(Path.t(), Path.t(), Path.t()) :: {:ok, map()} | {:error, term()}
  def evidence(coverdata, root, build_dir) do
    with :ok <- ensure_file(coverdata),
         :ok <- start_cover() do
      try do
        with :ok <- import_coverdata(coverdata),
             modules = :cover.imported_modules(),
             {:ok, index} <- beam_index(root, build_dir),
             {:ok, collected} <- collect(modules, index, %{lines: %{}, modules: %{}}) do
          {:ok,
           %{
             "sites" => build_sites(collected.lines),
             "modules" => collected.modules
           }}
        end
      after
        stop_cover()
      end
    end
  end

  @spec sites(Path.t(), Path.t(), Path.t()) :: {:ok, [map()]} | {:error, term()}
  def sites(coverdata, root, build_dir) do
    with {:ok, evidence} <- evidence(coverdata, root, build_dir) do
      {:ok, evidence["sites"]}
    end
  end

  @doc false
  @spec validate_manifest([map()], %{String.t() => String.t()}, %{String.t() => String.t()}) ::
          :ok | {:error, term()}
  def validate_manifest(files, expected_modules, reference_modules)
      when is_list(files) and is_map(expected_modules) and is_map(reference_modules) do
    paths =
      files
      |> Enum.map(fn
        %{"path" => path} when is_binary(path) -> path
        _other -> :error
      end)
      |> Enum.uniq()

    expected =
      Enum.reduce_while(expected_modules, {:ok, %{}}, fn
        {module, file}, {:ok, acc} when is_binary(module) and is_binary(file) ->
          {:cont, {:ok, Map.put(acc, module, file)}}

        _other, _acc ->
          {:halt, {:error, :invalid_manifest}}
      end)

    cond do
      :error in paths ->
        {:error, :invalid_manifest}

      true ->
        case expected do
          {:ok, expected} ->
            with :ok <- validate_manifest_files(paths, expected),
                 :ok <- validate_reference_modules(expected, reference_modules) do
              :ok
            end

          {:error, reason} ->
            {:error, reason}
        end
    end
  end

  def validate_manifest(_files, _expected_modules, _reference_modules),
    do: {:error, :invalid_manifest}

  defp validate_manifest_files(paths, expected) do
    case Enum.find(paths, fn path ->
           not Enum.any?(expected, fn {_module, file} -> file == path end)
         end) do
      nil -> :ok
      path -> {:error, {:missing_reference_file, path}}
    end
  end

  defp validate_reference_modules(expected, reference_modules) do
    expected
    |> Enum.sort_by(fn {module, _file} -> module end)
    |> Enum.find_value(:ok, fn {module, expected_file} ->
      case Map.fetch(reference_modules, module) do
        {:ok, ^expected_file} ->
          nil

        {:ok, actual_file} ->
          {:error, {:reference_module_file_mismatch, module, expected_file, actual_file}}

        :error ->
          {:error, {:missing_reference_module, module}}
      end
    end)
  end

  defp ensure_file(path) do
    if File.regular?(path), do: :ok, else: {:error, {:missing_coverdata, path}}
  end

  defp start_cover do
    with :ok <- ensure_cover_loaded() do
      case :cover.start() do
        {:ok, _pid} -> :ok
        {:error, reason} -> {:error, {:cover_start_failed, reason}}
      end
    end
  end

  defp ensure_cover_loaded do
    if Code.ensure_loaded?(:cover) do
      :ok
    else
      root = List.to_string(:code.root_dir())

      root
      |> Path.join("lib/tools-*/ebin")
      |> Path.wildcard()
      |> Enum.each(fn path -> :code.add_pathz(String.to_charlist(path)) end)

      _ = Application.ensure_all_started(:tools)

      if Code.ensure_loaded?(:cover), do: :ok, else: {:error, :cover_unavailable}
    end
  end

  defp stop_cover do
    _ = :cover.stop()
    :ok
  catch
    _, _ -> :ok
  end

  defp import_coverdata(path) do
    case :cover.import(String.to_charlist(path)) do
      :ok -> :ok
      {:error, reason} -> {:error, {:cover_import_failed, reason}}
    end
  end

  defp beam_index(root, build_dir) do
    root_abs = Path.expand(root)

    paths =
      Path.wildcard(Path.join([build_dir, "lib", "*", "ebin", "*.beam"]))

    Enum.reduce_while(paths, {:ok, %{}}, fn beam, {:ok, acc} ->
      case :beam_lib.chunks(String.to_charlist(beam), [:compile_info]) do
        {:ok, {module, [{:compile_info, info}]}} ->
          source =
            info
            |> Keyword.get(:source)
            |> to_string()

          source_abs =
            if Path.type(source) == :absolute,
              do: Path.expand(source),
              else: Path.expand(source, root_abs)

          rel = Path.relative_to(source_abs, root_abs)

          if String.starts_with?(rel, "..") do
            {:cont, {:ok, acc}}
          else
            {:cont, {:ok, Map.put(acc, module, rel)}}
          end

        _other ->
          {:cont, {:ok, acc}}
      end
    end)
  end

  defp collect([], _index, acc), do: {:ok, acc}

  defp collect([module | rest], index, acc) do
    with {:ok, file} <- module_file(module, index),
         {:ok, calls} <- analyse_calls(module),
         {:ok, coverage} <- analyse_coverage(module),
         :ok <- validate_module(module, calls, coverage) do
      lines =
        Map.update(acc.lines, file, calls, fn existing ->
          Map.merge(existing, calls, fn _line, a, b -> a + b end)
        end)

      modules = Map.put(acc.modules, Atom.to_string(module), file)

      collect(rest, index, %{lines: lines, modules: modules})
    else
      {:error, reason} -> {:error, reason}
    end
  end

  defp module_file(module, index) do
    case Map.fetch(index, module) do
      {:ok, file} ->
        {:ok, file}

      :error ->
        {:error, {:unmapped_cover_module, module}}
    end
  end

  defp analyse_calls(module) do
    case :cover.analyse(module, :calls, :line) do
      {:ok, items} when is_list(items) ->
        Enum.reduce_while(items, {:ok, %{}}, fn
          {{^module, line}, calls}, {:ok, acc}
          when is_integer(line) and is_integer(calls) and calls >= 0 ->
            if line > 0, do: {:cont, {:ok, Map.put(acc, line, calls)}}, else: {:cont, {:ok, acc}}

          {{^module, line}, _other}, {:ok, acc} when is_integer(line) and line <= 0 ->
            {:cont, {:ok, acc}}

          other, _acc ->
            {:halt, {:error, {:cover_calls_malformed, module, other}}}
        end)

      {:error, reason} ->
        {:error, {:cover_analyse_failed, module, :calls, reason}}
    end
  end

  defp analyse_coverage(module) do
    case :cover.analyse(module, :coverage, :line) do
      {:ok, items} when is_list(items) ->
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
                 {:error, {:cover_coverage_malformed, module, line, {covered, not_covered}}}}
            end

          {{^module, line}, _other}, {:ok, acc} when is_integer(line) and line <= 0 ->
            {:cont, {:ok, acc}}

          other, _acc ->
            {:halt, {:error, {:cover_coverage_malformed, module, other}}}
        end)

      {:error, reason} ->
        {:error, {:cover_analyse_failed, module, :coverage, reason}}
    end
  end

  defp validate_module(module, calls, coverage) do
    cond do
      Enum.sort(Map.keys(calls)) != Enum.sort(Map.keys(coverage)) ->
        {:error, {:cover_line_sets_differ, module}}

      Enum.any?(calls, fn {line, hits} -> Map.fetch!(coverage, line) != hits > 0 end) ->
        {:error, {:cover_calls_coverage_mismatch, module}}

      true ->
        :ok
    end
  end

  defp build_sites(lines) do
    lines
    |> Enum.flat_map(fn {file, file_lines} ->
      Enum.map(file_lines, fn {line, hits} ->
        %{
          "id" => Site.id("line", file, line, 1, nil),
          "file" => file,
          "line" => line,
          "column" => 1,
          "kind" => "line",
          "outcome" => nil,
          "hits" => hits
        }
      end)
    end)
    |> Enum.sort_by(fn site -> {site["file"], site["line"]} end)
  end
end
