defmodule Hering.Session do
  @moduledoc """
  Isolated instrumented runs for fixture modules.

  `run_fixture/2` reads a fixture source file, instruments it, compiles the
  module in memory for one `Hering.Runtime` run, invokes `run/1` with the
  scenario string and returns the canonical report including the semantic
  `result`. The instrumented module is purged and its runtime stopped after
  the run; no project source file or production build artifact is touched.

  These fixture APIs compile and load modules in the caller VM. They are
  intended for single-fixture contract and fidelity tests; they do not provide
  the disposable-BEAM isolation of standalone `mix hering` and must not be
  used for concurrent same-module runs in one VM.
  """

  alias Hering.{Instrumenter, Report, Runtime}

  @type t :: %{
          module: module(),
          run: Runtime.t(),
          sites: [map()],
          unsupported: [map()],
          completeness: map(),
          file_entry: map(),
          abs_path: String.t()
        }

  @doc """
  Reads `path`, resolves its project-relative POSIX path, instruments and
  compiles the fixture, and starts an isolated runtime for it.

  The caller is responsible for invoking `Session.finish/2` or
  `Session.stop/1` afterwards.
  """
  @spec start_fixture(Path.t(), keyword()) :: {:ok, t()} | {:error, term()}
  def start_fixture(path, opts \\ []) when is_binary(path) do
    abs = Path.expand(path)

    with {:ok, source} <- read_file(abs),
         {:ok, rel} <- relative_path(abs) do
      start_source(source, rel, abs, opts)
    end
  end

  @doc """
  Instruments and compiles `source` as if it lived at the project-relative
  path `file`.
  """
  @spec start_source(binary(), String.t(), keyword()) :: {:ok, t()} | {:error, term()}
  def start_source(source, file, opts \\ []) when is_binary(source) and is_binary(file) do
    start_source(source, file, file, opts)
  end

  defp start_source(source, file, compile_file, opts) do
    with {:ok, file_entry} <- file_entry(file, source),
         token = Runtime.new_token(),
         {:ok, instrumented} <- Instrumenter.instrument(source, file, token) do
      cond do
        instrumented.modules != [instrumented.module] ->
          {:error, {:multiple_modules, instrumented.modules}}

        Keyword.get(opts, :strict, false) and instrumented.unsupported != [] ->
          {:error, {:unsupported, instrumented.unsupported}}

        true ->
          compile_instrumented(instrumented, token, compile_file, file_entry)
      end
    end
  end

  defp compile_instrumented(instrumented, token, compile_file, file_entry) do
    ids =
      instrumented.sites
      |> Enum.reject(&(&1["kind"] == "line"))
      |> Enum.map(& &1["id"])

    purge_module(instrumented.module)

    try do
      {:ok, run} = Runtime.start(ids, token: token)

      case compile(Instrumenter.to_compilable(instrumented.ast), compile_file) do
        {:ok, module} when module == instrumented.module ->
          {:ok,
           %{
             module: module,
             run: run,
             sites: instrumented.sites,
             unsupported: instrumented.unsupported,
             completeness: instrumented.completeness,
             file_entry: file_entry,
             abs_path: compile_file
           }}

        {:ok, other} ->
          Runtime.stop(run)
          {:error, {:unexpected_module, other, instrumented.module}}

        {:error, reason} ->
          Runtime.stop(run)
          {:error, reason}
      end
    rescue
      exception -> {:error, {:start_error, exception}}
    end
  end

  @doc """
  Finalizes the session's runtime once, builds the canonical report from the
  finalized counts and `result`, then purges the compiled module. Failed
  finalization (invalidated, stopped, closed or registry-lost runs) returns an
  error and never builds a report from a diagnostic snapshot.
  """
  @spec finish(t(), term()) :: {:ok, map()} | {:error, term()}
  def finish(session, result) do
    try do
      case Runtime.finalize(session.run) do
        {:ok, snapshot, meta} ->
          line_hits = derive_line_hits(session.sites, snapshot)

          sites =
            Enum.map(session.sites, fn site ->
              hits =
                case site["kind"] do
                  "line" -> Map.get(line_hits, site["id"], 0)
                  _ -> Map.get(snapshot, site["id"], 0)
                end

              Map.put(site, "hits", hits)
            end)

          report =
            Report.build(
              [session.file_entry],
              sites,
              session.unsupported,
              [],
              session.completeness
            )
            |> Report.put_provenance(%{
              "mode" => "files",
              "files" => [session.file_entry["path"]]
            })
            |> Map.put("result", result)
            |> mark_quiescence_incomplete(meta)

          {:ok, report}

        {:error, reason} ->
          {:error, {:finalization_failed, reason}}
      end
    rescue
      exception in ArgumentError -> {:error, {:report_error, Exception.message(exception)}}
    after
      cleanup(session)
    end
  end

  @doc """
  Stops the session runtime and purges the compiled module. Safe to call
  repeatedly.
  """
  @spec stop(t()) :: :ok
  def stop(session) do
    cleanup(session)
    :ok
  end

  @doc """
  Runs `scenario` through the fixture's `run/1` and returns the canonical
  report including the semantic `result`.
  """
  @spec run_fixture(Path.t(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def run_fixture(path, scenario, opts \\ [])
      when is_binary(path) and is_binary(scenario) do
    case start_fixture(path, opts) do
      {:ok, session} ->
        try do
          result = apply(session.module, :run, [scenario])
          finish(session, result)
        rescue
          exception -> {:error, {:exception, exception}}
        catch
          kind, reason -> {:error, {kind, reason}}
        after
          cleanup(session)
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp mark_quiescence_incomplete(report, %{active_writers: []}), do: report

  defp mark_quiescence_incomplete(report, %{active_writers: pids}) do
    IO.puts(
      :stderr,
      "Hering evidence marked incomplete: #{length(pids)} active writer process(es) may still record hits after finalization"
    )

    completeness =
      Map.new(~w(line statement function branch condition), fn metric ->
        {metric, "incomplete"}
      end)

    Map.put(report, "completeness", completeness)
  end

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

  defp read_file(abs) do
    case File.read(abs) do
      {:ok, source} -> {:ok, source}
      {:error, reason} -> {:error, {:fixture_read_failed, abs, reason}}
    end
  end

  defp relative_path(abs) do
    rel = Path.relative_to(abs, File.cwd!())

    valid? =
      rel != "" and not String.starts_with?(rel, "/") and
        not String.contains?(rel, "\\") and
        Enum.all?(String.split(rel, "/"), &(&1 not in ["", ".", ".."]))

    if valid? do
      {:ok, rel}
    else
      {:error, {:fixture_outside_project, abs}}
    end
  end

  defp file_entry(file, source) do
    {:ok, Report.file(file, source)}
  rescue
    exception in ArgumentError -> {:error, {:invalid_fixture_path, Exception.message(exception)}}
  end

  defp compile(ast, file) do
    case Code.compile_quoted(ast, file) do
      [{module, _binary}] -> {:ok, module}
      [] -> {:error, :compile_produced_no_module}
      other -> {:error, {:unexpected_compile_result, other}}
    end
  rescue
    exception -> {:error, {:compile_error, Exception.message(exception)}}
  end

  defp cleanup(session) do
    if Process.alive?(self()) do
      safe_stop(session.run)
      purge_module(session.module)
    end

    :ok
  end

  defp safe_stop(run) do
    Runtime.stop(run)
  rescue
    _ -> :ok
  end

  defp purge_module(module) do
    _ = :code.purge(module)
    _ = :code.delete(module)
    _ = :code.purge(module)
    :ok
  end
end
