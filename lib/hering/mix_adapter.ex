defmodule Hering.MixAdapter do
  @moduledoc """
  Mix integration for Hering.

  This module implements Mix's `test_coverage` tool contract (`start/2`) and
  the shared project instrumentation used by `mix hering`.

  Only the current Mix project's `elixirc_paths` are instrumented; dependency
  sources under `deps/` are never instrumented (and therefore never appear in
  the report). Instrumented modules are compiled in memory and replace the
  loaded modules only in the running VM. Compiled beams in `_build` are never
  rewritten and source files are never modified. After the run the in-memory
  instrumented modules are purged, so later code loads the original beams
  from the build directory again.

  `mix test --cover` uses this adapter in-process: it is a compatibility entry
  point, not equivalent to the disposable-BEAM worker used by standalone
  `mix hering`, and it does not provide VM-level isolation for concurrent
  same-module runs. Strict isolated execution should use `mix hering`.
  """

  alias Hering.{Instrumenter, Report, Runtime}

  @doc """
  Mix `test_coverage` tool entry point (`mix test --cover`).

  Returns a zero-arity function that builds and writes the canonical report
  after the test suite finishes.
  """
  @spec start(String.t(), keyword()) :: (-> term())
  def start(_compile_path, opts) do
    case instrument_project(opts) do
      {:ok, state} ->
        fn -> finish_project(state, opts) end

      {:error, reason} ->
        Mix.raise("Hering coverage adapter failed: #{format_error(reason)}")
    end
  end

  @doc """
  Instruments every source file of the current Mix project and loads the
  instrumented modules into the VM.

  Options:

    * `:output` - report output directory (default `"cover"`)

  Returns `{:ok, state}` or `{:error, reason}`.
  """
  @spec instrument_project(keyword()) :: {:ok, map()} | {:error, term()}
  def instrument_project(opts \\ []) when is_list(opts) do
    try do
      config = Mix.Project.config()

      with {:ok, sources} <- collect_sources(config),
           token = Runtime.new_token(),
           {:ok, instrumented, excluded} <- instrument_sources(sources, token) do
        ids =
          instrumented
          |> Enum.flat_map(& &1.sites)
          |> Enum.reject(&(&1["kind"] == "line"))
          |> Enum.map(& &1["id"])

        case Runtime.start(ids, token: token) do
          {:ok, run} ->
            case load_instrumented(instrumented) do
              {:ok, loaded} ->
                {:ok,
                 %{
                   run: run,
                   modules: loaded,
                   sites: Enum.flat_map(instrumented, & &1.sites),
                   unsupported: Enum.flat_map(instrumented, & &1.unsupported),
                   files: Enum.map(sources, & &1.file_entry),
                   excluded: excluded
                 }}

              {:error, reason} ->
                Runtime.stop(run)
                {:error, reason}
            end
        end
      end
    rescue
      exception -> {:error, {:adapter_error, Exception.message(exception)}}
    end
  end

  @doc """
  Builds the canonical report, writes it to `<output>/hering.json` and
  restores the original module state by purging instrumented modules and
  stopping the runtime.

  Options:

    * `:output` - report directory (default `"cover"`)
    * `:announce` - whether to print the report path (default `true`)
  """
  @spec finish_project(map(), keyword()) :: {:ok, map(), String.t()}
  def finish_project(state, opts \\ []) when is_map(state) and is_list(opts) do
    try do
      snapshot = Runtime.snapshot(state.run)
      line_hits = derive_line_hits(state.sites, snapshot)

      sites =
        Enum.map(state.sites, fn site ->
          hits =
            case site["kind"] do
              "line" -> Map.get(line_hits, site["id"], 0)
              _ -> Map.get(snapshot, site["id"], 0)
            end

          Map.put(site, "hits", hits)
        end)

      report = Report.build(state.files, sites, state.unsupported, Map.get(state, :excluded, []))
      output = Keyword.get(opts, :output, "cover")
      File.mkdir_p!(output)
      path = Path.join(output, "hering.json")

      case Report.write(report, path) do
        :ok ->
          if Keyword.get(opts, :announce, true) do
            Mix.shell().info("Hering coverage report: #{Path.relative_to_cwd(path)}")
          end

          {:ok, report, path}

        {:error, reason} ->
          Mix.raise("could not write Hering report to #{path}: #{inspect(reason)}")
      end
    after
      stop_state(state)
    end
  end

  # --- Source collection ------------------------------------------------

  defp collect_sources(config) do
    paths = config[:elixirc_paths] || ["lib"]
    deps_path = Path.expand(Mix.Project.deps_path())

    files =
      paths
      |> Enum.flat_map(fn path ->
        Path.wildcard(Path.join(Path.expand(path), "**/*.ex"))
      end)
      |> Enum.map(&Path.expand/1)
      |> Enum.uniq()
      |> Enum.reject(&dependency_path?(&1, deps_path))
      |> Enum.sort()

    Enum.reduce_while(files, {:ok, []}, fn abs, {:ok, acc} ->
      rel = Path.relative_to(abs, File.cwd!())

      case File.read(abs) do
        {:ok, source} ->
          try do
            entry = %{
              rel: rel,
              abs: abs,
              source: source,
              file_entry: Report.file(rel, source)
            }

            {:cont, {:ok, [entry | acc]}}
          rescue
            exception in ArgumentError ->
              {:halt, {:error, {:invalid_source_path, rel, Exception.message(exception)}}}
          end

        {:error, reason} ->
          {:halt, {:error, {:read_failed, rel, reason}}}
      end
    end)
    |> case do
      {:ok, sources} -> {:ok, Enum.sort_by(sources, & &1.rel)}
      error -> error
    end
  end

  defp dependency_path?(abs, deps_path) do
    abs == deps_path or String.starts_with?(abs, deps_path <> "/")
  end

  defp instrument_sources(sources, token) do
    sources
    |> Enum.reduce_while({:ok, {[], []}}, fn source, {:ok, {instrumented_acc, excluded_acc}} ->
      case Instrumenter.instrument(source.source, source.rel, token) do
        {:ok, instrumented} ->
          if Hering.Runtime in instrumented.modules do
            # Instrumenting the hit-counter runtime itself would make its
            # hit primitive call itself; the runtime file is excluded
            # explicitly and never instrumented.
            excluded = %{
              "file" => source.rel,
              "line" => 1,
              "column" => 1,
              "kind" => "line",
              "reason" =>
                "Hering.Runtime is the hit counter runtime; instrumenting it would recurse"
            }

            {:cont, {:ok, {instrumented_acc, [excluded | excluded_acc]}}}
          else
            instrumented =
              instrumented
              |> Map.put(:abs, source.abs)
              |> Map.put(:rel, source.rel)

            {:cont, {:ok, {[instrumented | instrumented_acc], excluded_acc}}}
          end

        {:error, reason} ->
          {:halt, {:error, {:instrument_failed, source.rel, reason}}}
      end
    end)
    |> case do
      {:ok, {instrumented, excluded}} ->
        {:ok, Enum.reverse(instrumented), Enum.reverse(excluded)}

      error ->
        error
    end
  end

  # --- Loading and cleanup ----------------------------------------------

  defp load_instrumented(instrumented) do
    expected = instrumented |> Enum.flat_map(& &1.modules) |> Enum.uniq()
    # Soft-purge stale old versions only. Never hard-purge: when Hering
    # instruments itself, the MixAdapter/Instrumenter modules are executing
    # while their instrumented replacements are loaded, and a hard purge
    # would kill this process.
    Enum.each(expected, &soft_purge/1)
    previous = Code.compiler_options()
    Code.compiler_options(ignore_module_conflict: true)

    try do
      do_load(instrumented, [])
    after
      previous_value =
        cond do
          is_map(previous) -> Map.get(previous, :ignore_module_conflict, false)
          is_list(previous) -> Keyword.get(previous, :ignore_module_conflict, false)
          true -> false
        end

      Code.compiler_options(ignore_module_conflict: previous_value)
    end
  end

  defp do_load([], loaded), do: {:ok, loaded |> Enum.reverse() |> Enum.uniq()}

  defp do_load([instrumented | rest], loaded) do
    try do
      compiled =
        Code.compile_quoted(Instrumenter.to_compilable(instrumented.ast), instrumented.abs)

      modules = Enum.map(compiled, fn {module, _binary} -> module end)

      case Enum.find(instrumented.modules, &(&1 not in modules)) do
        nil ->
          do_load(rest, Enum.reverse(modules) ++ loaded)

        missing ->
          cleanup_loaded(modules ++ loaded)
          {:error, {:module_missing_after_compile, instrumented.rel, missing}}
      end
    rescue
      exception ->
        cleanup_loaded(loaded ++ instrumented.modules)
        {:error, {:compile_failed, instrumented.rel, Exception.message(exception)}}
    end
  end

  # Restore modules first, then stop the runtime as the very last expression:
  # when Hering instruments itself, this module's own instrumentation records
  # hits through `state.run`, so no instrumented statement may follow the stop.
  defp stop_state(state) do
    cleanup_loaded(state.modules)
    Runtime.stop(state.run)
  end

  defp cleanup_loaded(modules) do
    modules
    |> Enum.uniq()
    |> Enum.each(fn module ->
      _ = :code.soft_purge(module)
      _ = :code.delete(module)
      _ = :code.soft_purge(module)
      :ok
    end)
  end

  defp soft_purge(module) do
    _ = :code.soft_purge(module)
    :ok
  end

  # Line sites are derived from statement sites on the same line; the count is
  # the sum of statement hits on that line (same rule as Hering.Session).
  defp derive_line_hits(sites, snapshot) do
    sums =
      sites
      |> Enum.filter(&(&1["kind"] == "statement"))
      |> Enum.reduce(%{}, fn statement, acc ->
        hits = Map.get(snapshot, statement["id"], 0)
        Map.update(acc, {statement["file"], statement["line"]}, hits, &(&1 + hits))
      end)

    sites
    |> Enum.filter(&(&1["kind"] == "line"))
    |> Map.new(fn line_site ->
      {line_site["id"], Map.get(sums, {line_site["file"], line_site["line"]}, 0)}
    end)
  end

  defp format_error({:instrument_failed, rel, reason}) do
    "could not instrument #{rel}: #{inspect(reason)}"
  end

  defp format_error({:compile_failed, rel, message}) do
    "could not compile instrumented #{rel}: #{message}"
  end

  defp format_error(other), do: inspect(other)
end
