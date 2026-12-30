# Bounded compiler-assisted instrumentation feasibility experiment (WP26).
# Exercises public Macro.Env expansion APIs in real compiler environments,
# compiler tracer events, deferred macro wrapper hazards, trace API pollution,
# duplicate macro expansion side effects, and original source metadata limits.
# No production code is changed or loaded as an instrumenter here.

Code.require_file(Path.join(__DIR__, "runner_lib.exs"))

out_path =
  case System.argv() do
    [path] -> path
    _ -> System.get_env("HERING_SPIKE_OUT")
  end

defmodule HSImportMacro do
  defmacro foo(value), do: quote(do: {:macro_foo, unquote(value)})
end

defmodule HSImportFunction do
  def bar(value), do: {:function_bar, value}
end

defmodule HSAmbA do
  defmacro foo(value), do: quote(do: {:a_foo, unquote(value)})
end

defmodule HSAmbB do
  defmacro foo(value), do: quote(do: {:b_foo, unquote(value)})
end

defmodule HSRequired do
  defmacro req_macro(value), do: quote(do: {:required_macro, unquote(value)})
end

defmodule HSRequiredA do
  defmacro req_macro(value), do: quote(do: {:required_a, unquote(value)})
end

defmodule HSRequiredTargetB do
  defmacro req_macro(value), do: quote(do: {:required_b, unquote(value)})
end

defmodule HSAliasA do
  def value, do: :a
end

defmodule HSAliasB do
  def value, do: :b
end

defmodule HSAliasTarget do
  def value, do: :alias_target
end

defmodule HSProbe do
  defp normalize({:macro, module, fun}) when is_function(fun), do: {:macro, module}
  defp normalize(result), do: result

  defmacro import_probe(name, arity) do
    result =
      Macro.Env.expand_import(__CALLER__, [], name, arity, trace: false) |> normalize()

    quote do: unquote(Macro.escape(result))
  end

  defmacro import_trace_probe(name, arity) do
    result =
      Macro.Env.expand_import(__CALLER__, [], name, arity, trace: true) |> normalize()

    quote do: unquote(Macro.escape(result))
  end

  defmacro alias_probe(segments) do
    result = Macro.Env.expand_alias(__CALLER__, [], segments, trace: false)
    quote do: unquote(Macro.escape(result))
  end

  defmacro require_probe(segments, name, arity) do
    env = __CALLER__

    result =
      case Macro.Env.expand_alias(env, [], segments, trace: false) do
        {:alias, module} ->
          Macro.Env.expand_require(env, [], module, name, arity, trace: false) |> normalize()

        other ->
          {:alias_error, other}
      end

    quote do: unquote(Macro.escape(result))
  end

  defmacro local_defines(name, arity, kind) do
    result = Module.defines?(__CALLER__.module, {name, arity}, kind)
    quote do: unquote(result)
  end

  defmacro guard_context do
    quote do: unquote(Macro.Env.in_guard?(__CALLER__))
  end

  defmacro match_context do
    quote do: unquote(Macro.Env.in_match?(__CALLER__))
  end
end

defmodule HSWrapShape do
  defmacro shape(ast) do
    shape =
      case ast do
        {:&&, _, _} -> :raw_andand
        {:and, _, _} -> :raw_and
        _ -> :other
      end

    quote do: unquote(shape)
  end
end

defmodule HSWrapDefer do
  @moduledoc false
  # Identity wrapper used to model a deferred macro inserted by a source pass.
  defmacro wrap(ast), do: ast
end

defmodule HSDeferredResolution do
  defmacro alias_here(segments) do
    result = Macro.Env.expand_alias(__CALLER__, [], segments, trace: false)
    quote do: unquote(Macro.escape(result))
  end

  defmacro require_here(segments, name, arity) do
    env = __CALLER__

    result =
      case Macro.Env.expand_alias(env, [], segments, trace: false) do
        {:alias, module} ->
          case Macro.Env.expand_require(env, [], module, name, arity, trace: false) do
            {:macro, mod, fun} when is_function(fun) -> {:macro, mod}
            other -> other
          end

        other ->
          {:alias_error, other}
      end

    quote do: unquote(Macro.escape(result))
  end
end

defmodule HSSideEffect do
  defmacro bump do
    path = Application.fetch_env!(:hering_spike, :side_effect_path)
    File.write!(path, "expanded\n", [:append])
    quote do: :bumped
  end
end

defmodule HSSideEffectWrapper do
  defmacro inspect_and_return(call) do
    env = __CALLER__

    case call do
      {{:., _dot_meta, [target, name]}, call_meta, args} when is_list(args) ->
        module = Macro.expand(target, env)

        case Macro.Env.expand_require(env, [], module, name, length(args), trace: false) do
          {:macro, _mod, expander} when is_function(expander) ->
            _inspected = expander.(call_meta, args)
            :ok

          _ ->
            :ok
        end

      _ ->
        :ok
    end

    call
  end
end

defmodule HSGen do
  defmacro gen_if(flag) do
    quote do: if(unquote(flag), do: :generated_yes, else: :generated_no)
  end
end

defmodule HSTraceStore do
  use Agent

  def start do
    case Process.whereis(__MODULE__) do
      nil -> Agent.start_link(fn -> [] end, name: __MODULE__)
      _pid -> Agent.update(__MODULE__, fn _ -> [] end)
    end
  end

  def record(event) do
    Agent.update(__MODULE__, fn events -> [event | events] end)
  end

  def events do
    Agent.get(__MODULE__, &Enum.reverse/1)
  end
end

defmodule HSTracer do
  def trace(event, env) do
    HSTraceStore.record(%{
      event: event,
      env: %{
        module: env.module,
        file: env.file,
        line: env.line,
        function: env.function,
        context: env.context
      }
    })

    :ok
  end
end

defmodule HSAstInspectingMacro do
  defmacro shape(ast) do
    shape =
      case ast do
        {:&&, _, _} -> :raw_andand
        {:and, _, _} -> :raw_and
        _ -> :other
      end

    quote do: unquote(shape)
  end
end

capture = fn fun ->
  try do
    {:ok, fun.()}
  rescue
    exception -> {:error, exception.__struct__, Exception.message(exception)}
  catch
    kind, reason -> {:caught, kind, inspect(reason)}
  end
end

compile_and_run = fn module_name, source, fun_name ->
  compile_result = capture.(fn -> Code.compile_string(source, "#{module_name}.ex") end)

  case compile_result do
    {:ok, _modules} ->
      module = Module.concat([module_name])
      run_result = capture.(fn -> apply(module, fun_name, []) end)
      %{compile: :ok, run: run_result}

    other ->
      %{compile: other, run: nil}
  end
end

# --- Public Macro.Env API probes in real compiler environments ------------

resolution_source = """
defmodule ApiResolution do
  require HSProbe
  import HSImportMacro
  import HSImportFunction
  alias HSAliasTarget, as: AT
  require HSRequired, as: R

  def run do
    {
      HSProbe.import_probe(:foo, 1),
      HSProbe.import_probe(:bar, 1),
      HSProbe.import_probe(:missing, 0),
      HSProbe.alias_probe([:AT]),
      HSProbe.alias_probe([:Elixir, :AT]),
      HSProbe.require_probe([:R], :req_macro, 1),
      HSProbe.require_probe([:HSRequired], :req_macro, 1)
    }
  end
end
"""

ambiguity_source = """
defmodule ApiAmbiguity do
  require HSProbe
  import HSAmbA
  import HSAmbB

  def run, do: HSProbe.import_probe(:foo, 1)
end
"""

local_source = """
defmodule ApiLocal do
  require HSProbe
  defmacro local_pub(x), do: x
  defmacrop local_priv(x), do: x
  def helper_before(x), do: x

  def run do
    {
      HSProbe.import_probe(:local_pub, 1),
      HSProbe.import_probe(:local_priv, 1),
      HSProbe.import_probe(:helper_before, 1),
      HSProbe.local_defines(:helper_before, 1, :def),
      HSProbe.import_probe(:helper_after, 1),
      HSProbe.local_defines(:helper_after, 1, :def),
      HSProbe.guard_context()
    }
  end

  def helper_after(x), do: x
end
"""

branch_scope_source = """
defmodule ApiBranchScope do
  require HSProbe
  require HSDeferredResolution
  alias HSAliasA, as: X
  require HSRequiredA, as: T

  def run(flag) do
    if flag do
      alias HSAliasB, as: X
      HSDeferredResolution.alias_here([:X])
    else
      HSDeferredResolution.alias_here([:X])
    end
  end

  def required(flag) do
    if flag do
      alias HSRequiredTargetB, as: T
      HSDeferredResolution.require_here([:T], :req_macro, 1)
    else
      HSDeferredResolution.require_here([:T], :req_macro, 1)
    end
  end
end
"""

guard_source = """
defmodule ApiGuard do
  require HSProbe
  def probe(value) when HSProbe.guard_context() == true, do: value
  def run, do: probe(1)
end
"""

pattern_source = """
defmodule ApiPattern do
  require HSProbe
  def probe(HSProbe.match_context()) do
    :matched
  end

  def run, do: probe(true)
end
"""

branch_compile = capture.(fn -> Code.compile_string(branch_scope_source, "ApiBranchScope.ex") end)

branch_results =
  case branch_compile do
    {:ok, _} ->
      %{
        alias_true: capture.(fn -> ApiBranchScope.run(true) end),
        alias_false: capture.(fn -> ApiBranchScope.run(false) end),
        required_true: capture.(fn -> ApiBranchScope.required(true) end),
        required_false: capture.(fn -> ApiBranchScope.required(false) end)
      }

    error ->
      %{compile_error: error}
  end

api_results = %{
  resolution: compile_and_run.("ApiResolution", resolution_source, :run),
  ambiguity: compile_and_run.("ApiAmbiguity", ambiguity_source, :run),
  local: compile_and_run.("ApiLocal", local_source, :run),
  branch_scope: branch_results,
  guard: compile_and_run.("ApiGuard", guard_source, :run),
  pattern: compile_and_run.("ApiPattern", pattern_source, :run)
}

# --- Compiler tracer events -----------------------------------------------

Code.put_compiler_option(:tracers, [HSTracer])
HSTraceStore.start()

tracer_source = """
defmodule TraceTarget do
  require HSImportMacro
  import HSImportMacro, only: [foo: 1]
  require HSRequired
  require HSGen

  def one(flag) do
    if flag do
      foo(1)
    else
      HSRequired.req_macro(2)
    end
  end

  def same_line(flag), do: if(flag, do: 1, else: 2) && if(flag, do: 3, else: 4)
  def quoted, do: quote do: foo(1)
  def generated(flag), do: HSGen.gen_if(flag)
  def two_if(flag), do: [if(flag, do: 1, else: 2), if(flag, do: 3, else: 4)]
end
"""

Code.put_compiler_option(:tracers, [HSTracer])
Code.compile_string(tracer_source, "TraceTarget.ex")
tracer_events = HSTraceStore.events()
Code.put_compiler_option(:tracers, [])

event_summary = fn %{event: event, env: env} ->
  base = %{
    env_module: inspect(env.module),
    env_file: env.file,
    env_line: env.line,
    env_function: inspect(env.function),
    env_context: inspect(env.context)
  }

  case event do
    {:imported_macro, meta, mod, name, arity} ->
      Map.merge(base, %{type: :imported_macro, meta: inspect(meta), module: inspect(mod), name: Atom.to_string(name), arity: arity})

    {:imported_function, meta, mod, name, arity} ->
      Map.merge(base, %{type: :imported_function, meta: inspect(meta), module: inspect(mod), name: Atom.to_string(name), arity: arity})

    {:imported_quoted, meta, mod, name, arities} ->
      Map.merge(base, %{type: :imported_quoted, meta: inspect(meta), module: inspect(mod), name: Atom.to_string(name), arities: inspect(arities)})

    {:remote_macro, meta, mod, name, arity} ->
      Map.merge(base, %{type: :remote_macro, meta: inspect(meta), module: inspect(mod), name: Atom.to_string(name), arity: arity})

    {:remote_function, meta, mod, name, arity} ->
      Map.merge(base, %{type: :remote_function, meta: inspect(meta), module: inspect(mod), name: Atom.to_string(name), arity: arity})

    {:local_macro, meta, name, arity} ->
      Map.merge(base, %{type: :local_macro, meta: inspect(meta), name: Atom.to_string(name), arity: arity})

    {:local_function, meta, name, arity} ->
      Map.merge(base, %{type: :local_function, meta: inspect(meta), name: Atom.to_string(name), arity: arity})

    {:alias, meta, mod, as, opts} ->
      Map.merge(base, %{type: :alias, meta: inspect(meta), module: inspect(mod), as: inspect(as), opts: inspect(opts)})

    {:alias_expansion, meta, as, mod} ->
      Map.merge(base, %{type: :alias_expansion, meta: inspect(meta), as: inspect(as), module: inspect(mod)})

    {:alias_reference, meta, mod} ->
      Map.merge(base, %{type: :alias_reference, meta: inspect(meta), module: inspect(mod)})

    {:import, meta, mod, opts} ->
      Map.merge(base, %{type: :import, meta: inspect(meta), module: inspect(mod), opts: inspect(opts)})

    {:require, meta, mod, opts} ->
      Map.merge(base, %{type: :require, meta: inspect(meta), module: inspect(mod), opts: inspect(opts)})

    {:struct_expansion, meta, mod, keys} ->
      Map.merge(base, %{type: :struct_expansion, meta: inspect(meta), module: inspect(mod), keys: inspect(keys)})

    other ->
      Map.merge(base, %{type: :other, event: inspect(other)})
  end
end

trace_summaries = Enum.map(tracer_events, event_summary)

meta_duplicates =
  trace_summaries
  |> Enum.group_by(fn e ->
    {Map.get(e, :type), Map.get(e, :meta), Map.get(e, :module), Map.get(e, :name),
     Map.get(e, :arity), Map.get(e, :as)}
  end)
  |> Enum.filter(fn {_key, list} -> length(list) > 1 end)
  |> Enum.map(fn {_key, list} -> %{count: length(list), sample: List.first(list)} end)

trace_types = Enum.frequencies_by(trace_summaries, & &1.type)

internal_modules = [
  :elixir_def,
  :elixir_utils,
  :elixir_quote,
  :elixir_aliases,
  :elixir_import,
  Module,
  :erlang
]

internal_events =
  trace_summaries
  |> Enum.filter(fn e ->
    e[:module] in Enum.map(internal_modules, &inspect/1)
  end)

trace_report = %{
  total_events: length(trace_summaries),
  event_type_counts: trace_types,
  events: trace_summaries,
  duplicate_metadata_key_events: meta_duplicates,
  events_without_column_metadata:
    Enum.count(trace_summaries, fn e ->
      meta = Map.get(e, :meta, "")
      not String.contains?(meta, "column:")
    end),
  generated_metadata_examples:
    trace_summaries
    |> Enum.filter(&String.contains?(Map.get(&1, :meta, ""), "generated: true"))
    |> Enum.take(10),
  internal_module_event_count: length(internal_events),
  branch_or_condition_events: 0,
  tracer_is_transform_hook: false
}

# API resolution trace pollution: expanding imports with trace: true emits
# resolution events even when the call is never compiled.
Code.put_compiler_option(:tracers, [HSTracer])
HSTraceStore.start()

pollution_source = """
defmodule TracePollution do
  require HSProbe
  require HSImportMacro
  import HSImportMacro

  def run, do: HSProbe.import_trace_probe(:foo, 1)
end
"""

Code.compile_string(pollution_source, "TracePollution.ex")
pollution_events = HSTraceStore.events()
Code.put_compiler_option(:tracers, [])

pollution_foo_events =
  pollution_events
  |> Enum.filter(fn %{event: event} ->
    case event do
      {:imported_macro, _meta, HSImportMacro, :foo, 1} -> true
      _ -> false
    end
  end)

trace_report =
  trace_report
  |> Map.put(:api_expand_import_trace_pollution, %{
    emitted_imported_macro_foo_events:
      length(pollution_foo_events),
    pollution_source: pollution_source,
    events: Enum.map(pollution_events, event_summary)
  })

# --- Deferred wrapper hazards ---------------------------------------------

wrapper_source = """
defmodule WrappedArg do
  require HSAstInspectingMacro
  require HSWrapDefer
  def direct, do: HSAstInspectingMacro.shape(1 && 2)
  def wrapped_inside, do: HSAstInspectingMacro.shape(HSWrapDefer.wrap(1 && 2))
  def wrapped_outside, do: HSWrapDefer.wrap(HSAstInspectingMacro.shape(1 && 2))
end
"""

wrapper_compile = capture.(fn -> Code.compile_string(wrapper_source, "WrappedArg.ex") end)

wrapper_results =
  case wrapper_compile do
    {:ok, _} ->
      %{
        compile: :ok,
        direct: capture.(fn -> WrappedArg.direct() end),
        wrapped_inside_arg: capture.(fn -> WrappedArg.wrapped_inside() end),
        wrapped_outside_arg: capture.(fn -> WrappedArg.wrapped_outside() end)
      }

    error ->
      %{compile: error}
  end

# Branch-position macro wrapper sees the real branch-local environment.
wrapper_scope_source = """
defmodule WrappedBranchScope do
  require HSDeferredResolution
  alias HSAliasA, as: X
  require HSRequiredA, as: T

  def run(flag) do
    if flag do
      alias HSAliasB, as: X
      alias HSRequiredTargetB, as: T
      {
        HSDeferredResolution.alias_here([:X]),
        HSDeferredResolution.require_here([:T], :req_macro, 1)
      }
    else
      {
        HSDeferredResolution.alias_here([:X]),
        HSDeferredResolution.require_here([:T], :req_macro, 1)
      }
    end
  end
end
"""

wrapper_scope_compile =
  capture.(fn -> Code.compile_string(wrapper_scope_source, "WrappedBranchScope.ex") end)

wrapper_scope_results =
  case wrapper_scope_compile do
    {:ok, _} ->
      %{
        compile: :ok,
        true_branch: capture.(fn -> WrappedBranchScope.run(true) end),
        false_branch: capture.(fn -> WrappedBranchScope.run(false) end)
      }

    error ->
      %{compile: error}
  end

# Duplicate compile-time macro execution when a wrapper inspects expansion and
# then returns the original call for the compiler to expand again.
side_effect_dir = Path.join(System.tmp_dir!(), "hering_spike_side_effect")
File.rm_rf!(side_effect_dir)
File.mkdir_p!(side_effect_dir)

side_effect_count = fn path -> path |> File.read!() |> String.split("\n", trim: true) |> length() end

baseline_effect_path = Path.join(side_effect_dir, "baseline.log")
Application.put_env(:hering_spike, :side_effect_path, baseline_effect_path)

baseline_effect_source = """
defmodule SideEffectBaseline do
  require HSSideEffect
  def run, do: HSSideEffect.bump()
end
"""

baseline_effect_compile =
  capture.(fn ->
    Code.compile_string(baseline_effect_source, "SideEffectBaseline.ex")
    :ok
  end)

baseline_effect_count =
  if File.exists?(baseline_effect_path), do: side_effect_count.(baseline_effect_path), else: 0

inspected_effect_path = Path.join(side_effect_dir, "inspected.log")
Application.put_env(:hering_spike, :side_effect_path, inspected_effect_path)

inspected_effect_source = """
defmodule SideEffectInspected do
  require HSSideEffect
  require HSSideEffectWrapper
  def run, do: HSSideEffectWrapper.inspect_and_return(HSSideEffect.bump())
end
"""

inspected_effect_compile =
  capture.(fn ->
    Code.compile_string(inspected_effect_source, "SideEffectInspected.ex")
    :ok
  end)

inspected_effect_count =
  if File.exists?(inspected_effect_path),
    do: side_effect_count.(inspected_effect_path),
    else: 0

side_effect_report = %{
  baseline_compile: baseline_effect_compile,
  baseline_macro_expansions: baseline_effect_count,
  inspected_compile: inspected_effect_compile,
  inspected_macro_expansions: inspected_effect_count,
  duplicate_on_inspect_then_return: inspected_effect_count > baseline_effect_count
}

# --- Source metadata for generated/quoted sites ---------------------------

generated_source = """
defmodule GeneratedSourceMeta do
  require HSGen
  def run(flag), do: HSGen.gen_if(flag)
  def quoted do
    quote do
      if(true, do: :q_yes, else: :q_no)
    end
  end
end
"""

Code.put_compiler_option(:tracers, [HSTracer])
HSTraceStore.start()
Code.compile_string(generated_source, "GeneratedSourceMeta.ex")
generated_events = HSTraceStore.events()
Code.put_compiler_option(:tracers, [])

generated_report = %{
  events: Enum.map(generated_events, event_summary),
  run_true: capture.(fn -> GeneratedSourceMeta.run(true) end),
  run_false: capture.(fn -> GeneratedSourceMeta.run(false) end),
  quoted_returns_if_ast: match?({:if, _, _}, GeneratedSourceMeta.quoted())
}

report = %{
  runtime: %{
    elixir: System.version(),
    otp_release: System.otp_release(),
    erts: to_string(:erlang.system_info(:version))
  },
  macro_env_api: api_results,
  tracer: trace_report,
  deferred_wrapper: %{
    ast_shape: wrapper_results,
    branch_scope: wrapper_scope_results,
    duplicate_expansion: side_effect_report,
    generated_source: generated_report
  }
}

json = report |> HeringSpike.JsonSafe.convert() |> JSON.encode!()

if out_path do
  File.mkdir_p!(Path.dirname(out_path))
  File.write!(out_path, json <> "\n")
end

IO.puts(
  JSON.encode!(
    HeringSpike.JsonSafe.convert(%{
      resolution: api_results.resolution,
      ambiguity: api_results.ambiguity,
      local: api_results.local,
      branch_scope: wrapper_scope_results,
      wrapper_shape: wrapper_results,
      duplicate_expansion: side_effect_report,
      tracer_events: trace_report.total_events,
      tracer_duplicates: length(trace_report.duplicate_metadata_key_events),
      api_pollution_foo_events: trace_report.api_expand_import_trace_pollution.emitted_imported_macro_foo_events
    })
  )
)
