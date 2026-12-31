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
  alias Hering.Instrumentation.Context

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
      with :ok <- invalidate_output(opts),
           config = Mix.Project.config(),
           {:ok, prepared} <- prepare_project(config),
           {:ok, run} <- start_runtime(prepared) do
        case load_instrumented(prepared.instrumented) do
          {:ok, loaded} ->
            {:ok, build_state(run, loaded, prepared)}

          {:error, reason} ->
            Runtime.stop(run)
            {:error, reason}
        end
      end
    rescue
      exception -> {:error, {:adapter_error, Exception.message(exception)}}
    end
  end

  defp invalidate_output(opts) do
    output = Keyword.get(opts, :output, "cover")
    path = Path.join(output, "hering.json")

    case File.rm(path) do
      :ok -> :ok
      {:error, :enoent} -> :ok
      {:error, reason} -> {:error, {:stale_report_removal_failed, path, reason}}
    end
  end

  @doc """
  Instruments the current project and compiles the instrumented modules through
  the Mix compiler's dependency scheduling, for standalone worker execution.

  The resolved project sources are prepared as dependency-correct compile
  wrappers in an isolated mirror directory; the worker project configuration
  points `elixirc_paths` at that mirror for one normal `Mix.Task.run("compile")`
  pass. Each wrapper compiles the original instrumented AST with the original
  absolute source path, so logical source metadata, compile hooks, macros,
  structs and protocol implementations follow the same Mix/Elixir compiler
  scheduling as an uninstrumented build, but with a single compilation pass.

  Options:

    * `:compile_dir` - writable temporary directory for the compile mirror
      (defaults to a unique directory under the system temp directory)

  Returns `{:ok, state}` or `{:error, reason}`. Unsupported project lifecycle
  configurations (umbrella projects, non-standard compilers or custom parser
  options) are rejected conservatively instead of being approximated.
  """
  @spec instrument_worker_project(keyword()) :: {:ok, map()} | {:error, term()}
  def instrument_worker_project(opts \\ []) when is_list(opts) do
    try do
      config = Mix.Project.config()

      with :ok <- validate_worker_lifecycle(config),
           {:ok, prepared} <- prepare_project(config),
           {:ok, run} <- start_runtime(prepared) do
        mirror_dir =
          opts[:compile_dir] ||
            Path.join(System.tmp_dir!(), "hering_compile_#{System.unique_integer([:positive])}")

        try do
          with {:ok, _mirror} <-
                 prepare_compile_mirror(
                   prepared.instrumented ++ prepared.uninstrumented,
                   mirror_dir
                 ),
               {:ok, _project} <- override_project_config(mirror_dir, config),
               :ok <- compile_with_mix_compiler(prepared) do
            {:ok, build_state(run, expected_modules(prepared.instrumented), prepared)}
          else
            {:error, reason} ->
              Runtime.stop(run)
              {:error, reason}
          end
        rescue
          exception ->
            Runtime.stop(run)
            reraise exception, __STACKTRACE__
        catch
          kind, reason ->
            Runtime.stop(run)
            :erlang.raise(kind, reason, __STACKTRACE__)
        end
      end
    rescue
      exception -> {:error, {:adapter_error, Exception.message(exception)}}
    end
  end

  @doc """
  Returns the canonical source manifest (`path`/`sha256` entries) for the
  current Mix project's supported Elixir source scope.
  """
  @spec source_manifest() :: {:ok, [map()]} | {:error, term()}
  def source_manifest do
    with {:ok, sources} <- collect_sources(Mix.Project.config()) do
      {:ok, Enum.map(sources, & &1.file_entry)}
    end
  end

  @doc """
  Finalizes the runtime once, builds the canonical report, writes it to
  `<output>/hering.json` and restores the original module state by purging
  instrumented modules. Failed finalization raises and never writes a report.

  Options:

    * `:output` - report directory (default `"cover"`)
    * `:announce` - whether to print the report path (default `true`)
    * `:line_sites` - owner-approved separate `:cover` reference line sites
      (replaces Hering's derived line sites; the four other metrics unchanged)
    * `:line_completeness` - explicit completeness value for `:line_sites`
      (`"complete"`, `"incomplete"` or `"unknown"`); defaults to `"unknown"`
      because reference line sites alone are not completeness evidence
    * `:instrumentation` - instrumentation identity for the selected line
      measurement origin
  """
  @spec finish_project(map(), keyword()) :: {:ok, map(), String.t()}
  def finish_project(state, opts \\ []) when is_map(state) and is_list(opts) do
    try do
      case Runtime.finalize(state.run) do
        {:ok, snapshot, meta} ->
          completeness = Map.get(state, :completeness, default_adapter_completeness())

          line_sites = Keyword.get(opts, :line_sites)
          line_completeness = Keyword.get(opts, :line_completeness, "unknown")
          instrumentation = Keyword.get(opts, :instrumentation)

          completeness =
            if is_list(line_sites) do
              Map.put(completeness, "line", line_completeness)
            else
              completeness
            end

          scope =
            Map.get(state, :scope, %{
              "mode" => "files",
              "files" => Enum.map(state.files, & &1["path"])
            })

          extra_opts =
            []
            |> then(fn acc ->
              if is_list(line_sites), do: [{:line_sites, line_sites} | acc], else: acc
            end)
            |> then(fn acc ->
              if instrumentation, do: [{:instrumentation, instrumentation} | acc], else: acc
            end)

          report =
            Report.finalize(
              state.files,
              state.sites,
              state.unsupported,
              Map.get(state, :excluded, []),
              completeness,
              snapshot,
              finalize_options(state, scope, meta.active_writers) ++ extra_opts
            )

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

        {:error, reason} ->
          Mix.raise("Hering runtime finalization failed: #{inspect(reason)}")
      end
    after
      stop_state(state)
    end
  end

  # --- Worker compiler integration --------------------------------------

  defp finalize_options(state, scope, active_writers) do
    base = [provenance: scope, active_writers: active_writers]

    case Map.get(state, :build) do
      build when is_map(build) -> [{:build, build} | base]
      _other -> base
    end
  end

  defp prepare_project(config) do
    with {:ok, sources} <- collect_sources(config),
         {:ok, scope} <- provenance_scope(config),
         token = Runtime.new_token(),
         module_index = Context.index_sources(Enum.map(sources, & &1.source)),
         {:ok, instrumented, excluded, skipped} <-
           instrument_sources(sources, token, module_index),
         {:ok, uninstrumented} <- parse_skipped_sources(skipped) do
      build =
        Report.build_identity(
          project_root: project_root(),
          mix_config: config
        )

      {:ok,
       %{
         sources: sources,
         instrumented: instrumented,
         uninstrumented: uninstrumented,
         excluded: excluded,
         token: token,
         scope: scope,
         build: build
       }}
    end
  end

  defp project_root do
    case Mix.Project.project_file() do
      path when is_binary(path) -> path |> Path.expand() |> Path.dirname()
      _other -> File.cwd!()
    end
  end

  defp provenance_scope(config) do
    roots =
      config[:elixirc_paths] || ["lib"]

    roots =
      roots
      |> Enum.map(&Path.relative_to_cwd(Path.expand(&1)))
      |> Enum.uniq()
      |> Enum.sort()

    if Enum.any?(roots, &(Path.type(&1) != :relative or String.starts_with?(&1, ".."))) do
      {:error, {:unsupported_scope_root, roots}}
    else
      {:ok, %{"mode" => "roots", "roots" => roots, "extensions" => [".ex"], "exclusions" => []}}
    end
  end

  defp parse_skipped_sources(skipped) do
    Enum.reduce_while(skipped, {:ok, []}, fn source, {:ok, acc} ->
      try do
        ast = Code.string_to_quoted!(source.source, columns: true)

        entry = %{
          rel: source.rel,
          abs: source.abs,
          ast: ast,
          modules: source.modules
        }

        {:cont, {:ok, [entry | acc]}}
      rescue
        exception ->
          {:halt,
           {:error, {:skipped_source_parse_failed, source.rel, Exception.message(exception)}}}
      end
    end)
    |> case do
      {:ok, entries} -> {:ok, Enum.reverse(entries)}
      error -> error
    end
  end

  defp start_runtime(prepared) do
    ids =
      prepared.instrumented
      |> Enum.flat_map(& &1.sites)
      |> Enum.reject(&(&1["kind"] == "line"))
      |> Enum.map(& &1["id"])

    Runtime.start(ids, token: prepared.token)
  end

  defp build_state(run, modules, prepared) do
    %{
      run: run,
      modules: modules,
      sites: Enum.flat_map(prepared.instrumented, & &1.sites),
      unsupported: Enum.flat_map(prepared.instrumented, & &1.unsupported),
      files: Enum.map(prepared.sources, & &1.file_entry),
      manifest_modules: manifest_modules(prepared.instrumented ++ prepared.uninstrumented),
      excluded: prepared.excluded,
      scope: prepared.scope,
      build: Map.get(prepared, :build),
      completeness: aggregate_completeness(prepared.instrumented, prepared.excluded)
    }
  end

  defp manifest_modules(sources) do
    Enum.reduce(sources, %{}, fn source, acc ->
      Enum.reduce(source.modules, acc, fn module, acc ->
        Map.put(acc, Atom.to_string(module), source.rel)
      end)
    end)
  end

  defp aggregate_completeness(instrumented, excluded) do
    metrics = ~w(line statement function branch condition)

    Map.new(metrics, fn metric ->
      states = Enum.map(instrumented, fn source -> Map.fetch!(source.completeness, metric) end)

      state =
        cond do
          "incomplete" in states ->
            "incomplete"

          "unknown" in states ->
            "unknown"

          excluded != [] ->
            "unknown"

          true ->
            "complete"
        end

      {metric, state}
    end)
  end

  defp default_adapter_completeness do
    Map.new(~w(line statement function branch condition), &{&1, "unknown"})
  end

  defp expected_modules(sources) do
    sources
    |> Enum.flat_map(& &1.modules)
    |> Enum.uniq()
  end

  defp validate_worker_lifecycle(config) do
    cond do
      Mix.Project.umbrella?() ->
        {:error, {:unsupported_lifecycle, :umbrella}}

      (config[:compilers] || Mix.compilers()) != Mix.compilers() ->
        {:error, {:unsupported_lifecycle, {:compilers, config[:compilers] || Mix.compilers()}}}

      custom_parser_options?(config) ->
        {:error, {:unsupported_lifecycle, :custom_parser_options}}

      true ->
        :ok
    end
  end

  defp custom_parser_options?(config) do
    options = config[:elixirc_options] || []
    Keyword.get(options, :parser_options, []) not in [[], nil]
  end

  defp prepare_compile_mirror(instrumented, mirror_dir) do
    File.rm_rf!(mirror_dir)
    File.mkdir_p!(Path.join(mirror_dir, "asts"))

    Enum.with_index(instrumented)
    |> Enum.reduce_while({:ok, %{}}, fn {source, index}, {:ok, acc} ->
      ast_path = Path.join([mirror_dir, "asts", "source_#{index}.etf"])
      wrapper_path = Path.join([mirror_dir, "sources", "source_#{index}.ex"])

      try do
        File.mkdir_p!(Path.dirname(wrapper_path))
        ast = Instrumenter.to_compilable(source.ast)
        File.write!(ast_path, :erlang.term_to_binary(ast))

        wrapper = """
        Code.compile_quoted(
          :erlang.binary_to_term(File.read!(#{inspect(ast_path)})),
          #{inspect(source.abs)}
        )
        """

        File.write!(wrapper_path, wrapper)
        {:cont, {:ok, Map.put(acc, source.rel, wrapper_path)}}
      rescue
        exception ->
          {:halt, {:error, {:mirror_failed, source.rel, Exception.message(exception)}}}
      end
    end)
  end

  defp override_project_config(mirror_dir, config) do
    original = Mix.Project.get!()
    project_file = Mix.Project.project_file()
    app = config[:app]
    config_key = {__MODULE__, :worker_project_config, System.unique_integer([:positive])}
    worker_config = Keyword.put(config, :elixirc_paths, [mirror_dir])
    :persistent_term.put(config_key, worker_config)

    module =
      Module.concat(
        Hering.WorkerProject,
        "P#{System.unique_integer([:positive, :monotonic])}"
      )

    _compiled =
      Module.create(
        module,
        quote do
          def project, do: :persistent_term.get(unquote(Macro.escape(config_key)))

          def application do
            if function_exported?(unquote(original), :application, 0) do
              unquote(original).application()
            else
              []
            end
          end
        end,
        Macro.Env.location(__ENV__)
      )

    Mix.Project.pop()
    Mix.Project.push(module, project_file, app)
    {:ok, %{module: module, original: original, config_key: config_key}}
  rescue
    exception -> {:error, {:project_override_failed, Exception.message(exception)}}
  end

  defp compile_with_mix_compiler(prepared) do
    previous = Code.compiler_options()
    Code.compiler_options(ignore_module_conflict: true)

    try do
      Mix.Task.run("compile")

      case find_missing_module(prepared.instrumented ++ prepared.uninstrumented) do
        nil ->
          remap_original_app_dirs()
          :ok

        {rel, module} ->
          {:error, {:module_missing_after_compile, rel, module}}
      end
    rescue
      exception in [CompileError, Mix.Error] ->
        {:error, {:compile_failed, Exception.message(exception)}}

      exception ->
        {:error, {:compile_failed, Exception.message(exception)}}
    catch
      kind, reason ->
        {:error, {:compile_failed, "#{kind}: #{inspect(reason)}"}}
    after
      restore_compiler_option(previous)
    end
  end

  # Keep `Application.app_dir/1` and application resource lookup anchored to
  # the project's real build tree (baseline semantics) while still loading and
  # running the instrumented beams from the isolated build copy. For the
  # current project app, copy the instrumented beam files to a neutral ebin
  # directory (so module loading still prefers instrumented code), remove the
  # isolated `/lib/<app>/ebin` path, and append the original ebin directory so
  # `:code.lib_dir/1` resolves to the real project build path.
  defp remap_original_app_dirs do
    with original_build when is_binary(original_build) <-
           System.get_env("HERING_WORKER_ORIGINAL_BUILD_PATH"),
         true <- original_build != "",
         config = Mix.Project.config(),
         app when is_atom(app) and not is_nil(app) <- config[:app] do
      app_name = Atom.to_string(app)
      isolated_ebin = Mix.Project.compile_path(config)
      isolated_app = Path.join(isolated_ebin, app_name <> ".app")
      original_ebin = Path.join([original_build, "lib", app_name, "ebin"])
      original_app = Path.join(original_ebin, app_name <> ".app")

      if File.regular?(isolated_app) and File.regular?(original_app) do
        beam_dir = Path.join(Mix.Project.build_path(config), "hering_project_beams")
        File.rm_rf!(beam_dir)
        File.mkdir_p!(beam_dir)

        isolated_ebin
        |> Path.join("*.beam")
        |> Path.wildcard()
        |> Enum.each(fn beam ->
          File.cp!(beam, Path.join(beam_dir, Path.basename(beam)))
        end)

        Code.prepend_path(beam_dir)
        _ = Code.delete_path(isolated_ebin)
        _ = :code.add_pathz(String.to_charlist(original_ebin))
      end
    end

    :ok
  end

  defp find_missing_module(instrumented) do
    Enum.find_value(instrumented, fn source ->
      case Enum.find(source.modules, fn module -> not Code.ensure_loaded?(module) end) do
        nil -> nil
        module -> {source.rel, module}
      end
    end)
  end

  defp restore_compiler_option(previous) do
    previous_value =
      cond do
        is_map(previous) -> Map.get(previous, :ignore_module_conflict, false)
        is_list(previous) -> Keyword.get(previous, :ignore_module_conflict, false)
        true -> false
      end

    Code.compiler_options(ignore_module_conflict: previous_value)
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

  defp instrument_sources(sources, token, module_index) do
    sources
    |> Enum.reduce_while({:ok, {[], [], []}}, fn source,
                                                 {:ok,
                                                  {instrumented_acc, excluded_acc, skipped_acc}} ->
      case Instrumenter.instrument(source.source, source.rel, token, module_index: module_index) do
        {:ok, instrumented} ->
          if Hering.Runtime in instrumented.modules do
            # Instrumenting the hit-counter runtime itself would make its
            # hit primitive call itself; the runtime file is excluded
            # explicitly and never instrumented. The worker still compiles it
            # uninstrumented so the runtime module is available for injected
            # calls.
            excluded = %{
              "file" => source.rel,
              "line" => 1,
              "column" => 1,
              "kind" => "line",
              "reason" =>
                "Hering.Runtime is the hit counter runtime; instrumenting it would recurse"
            }

            skipped = %{
              rel: source.rel,
              abs: source.abs,
              source: source.source,
              modules: instrumented.modules
            }

            {:cont, {:ok, {instrumented_acc, [excluded | excluded_acc], [skipped | skipped_acc]}}}
          else
            instrumented =
              instrumented
              |> Map.put(:abs, source.abs)
              |> Map.put(:rel, source.rel)

            {:cont, {:ok, {[instrumented | instrumented_acc], excluded_acc, skipped_acc}}}
          end

        {:error, reason} ->
          {:halt, {:error, {:instrument_failed, source.rel, reason}}}
      end
    end)
    |> case do
      {:ok, {instrumented, excluded, skipped}} ->
        {:ok, Enum.reverse(instrumented), Enum.reverse(excluded), Enum.reverse(skipped)}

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

  defp format_error({:instrument_failed, rel, reason}) do
    "could not instrument #{rel}: #{inspect(reason)}"
  end

  defp format_error({:compile_failed, rel, message}) do
    "could not compile instrumented #{rel}: #{message}"
  end

  defp format_error(other), do: inspect(other)
end
