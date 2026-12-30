# Child-process runner for one fixture in baseline or instrumented mode.
# Results are written as an external term to HERING_SPIKE_OUT so the
# orchestrator can compare structured values without JSON atom loss.

mode = System.fetch_env!("HERING_SPIKE_MODE") |> String.to_atom()
file = System.fetch_env!("HERING_SPIKE_FILE")
source_path = System.fetch_env!("HERING_SPIKE_SOURCE")
out_path = System.fetch_env!("HERING_SPIKE_OUT")
scenarios = System.get_env("HERING_SPIKE_SCENARIOS", "") |> String.split(",", trim: true)
trace? = System.get_env("HERING_SPIKE_TRACE", "0") == "1"

if mode == :instrumented do
  Code.prepend_path(System.fetch_env!("HERING_SPIKE_EBIN"))
end

Code.require_file(Path.join(__DIR__, "support.exs"))
HeringSpike.Recorder.start()

if trace? do
  HeringSpike.Tracer.start()
  Code.put_compiler_option(:tracers, [HeringSpike.Tracer])
end

source = File.read!(source_path)
module = Module.concat(String.split(System.fetch_env!("HERING_SPIKE_MODULE"), "."))

capture = fn fun ->
  try do
    {:ok, fun.()}
  rescue
    exception -> {:exception, exception.__struct__, Exception.message(exception)}
  catch
    kind, reason -> {:caught, kind, inspect(reason)}
  end
end

compile_baseline = fn ->
  try do
    {:ok, Code.compile_string(source, file)}
  rescue
    exception -> {:compile_error, exception.__struct__, Exception.message(exception)}
  catch
    kind, reason -> {:compile_caught, kind, inspect(reason)}
  end
end

run_scenarios = fn fun ->
  Map.new(scenarios, fn scenario ->
    HeringSpike.Recorder.reset()
    outcome = capture.(fn -> fun.(scenario) end)
    snapshot = HeringSpike.Recorder.snapshot()
    {scenario, %{outcome: outcome, events: snapshot.events, counts: snapshot.counts}}
  end)
end

result =
  case mode do
    :baseline ->
      compile = compile_baseline.()

      trace_events =
        if trace? do
          events = HeringSpike.Tracer.events()
          Code.put_compiler_option(:tracers, [])
          events
        else
          []
        end

      case compile do
        {:ok, modules} ->
          scenarios_result =
            run_scenarios.(fn scenario -> apply(module, :run, [scenario]) end)

          %{
            mode: :baseline,
            file: file,
            compile: {:ok, Enum.map(modules, fn {mod, _} -> mod end)},
            trace_events: trace_events,
            scenarios: scenarios_result
          }

        error ->
          %{
            mode: :baseline,
            file: file,
            compile: error,
            trace_events: trace_events,
            scenarios: %{}
          }
      end

    :instrumented ->
      strict =
        case Hering.Session.start_source(source, file, strict: true) do
          {:ok, session} ->
            Hering.Session.stop(session)
            :ok

          {:error, reason} ->
            {:error, reason}
        end

      baseline_compile = compile_baseline.()

      scenarios_result =
        case baseline_compile do
          {:ok, _modules} ->
            Map.new(scenarios, fn scenario ->
              HeringSpike.Recorder.reset()

              case Hering.Session.start_source(source, file) do
                {:ok, session} ->
                  outcome = capture.(fn -> apply(module, :run, [scenario]) end)
                  finished = Hering.Session.finish(session, outcome)
                  snapshot = HeringSpike.Recorder.snapshot()

                  entry =
                    case finished do
                      {:ok, report} ->
                        %{
                          outcome: outcome,
                          events: snapshot.events,
                          counts: snapshot.counts,
                          sites: report["sites"],
                          unsupported: report["unsupported"],
                          completeness: report["completeness"],
                          summary: report["summary"],
                          files: report["files"]
                        }

                      {:error, reason} ->
                        %{
                          outcome: outcome,
                          events: snapshot.events,
                          counts: snapshot.counts,
                          finish_error: reason
                        }
                    end

                  {scenario, entry}

                {:error, reason} ->
                  {scenario, %{start_error: reason}}
              end
            end)

          error ->
            %{compile_error: error}
        end

      %{
        mode: :instrumented,
        file: file,
        trace_events: [],
        strict: strict,
        scenarios: scenarios_result
      }
  end

File.write!(out_path, Base.encode64(:erlang.term_to_binary(result)))
