# Focused reproduction of scope contamination and shadowed/qualified/default-arity
# operator/macro resolution, with compiler tracer events from the uninstrumented
# baseline compilation and original/instrumented runtime results in separate
# fresh BEAMs.

Code.require_file(Path.join(__DIR__, "runner_lib.exs"))

out_path =
  case System.argv() do
    [path] -> path
    _ -> System.get_env("HERING_SPIKE_OUT")
  end

fixtures_dir = "experiments/compiler_integration/fixtures"

probes = [
  {"scope_leak_import.ex", "HeringSpike.ScopeLeakImport",
   ["import_then", "import_else", "nested_after"]},
  {"scope_leak_alias.ex", "HeringSpike.ScopeLeakAlias", ["alias_then", "alias_else"]},
  {"shadowed_imported_ops.ex", "HeringSpike.ShadowedImportedOps",
   ["and", "or", "andand", "oror", "if", "unless", "default_macro_shape"]},
  {"shadowed_local_ops.ex", "HeringSpike.ShadowedLocalOps",
   ["and", "or", "andand", "oror", "if", "unless"]},
  {"shadowed_qualified_if.ex", "HeringSpike.ShadowedQualifiedIf", ["if", "unless"]},
  {"shadowed_if_function.ex", "HeringSpike.ShadowedIfFunction", ["if_false", "unless_true"]},
  {"macro_args.ex", "HeringSpike.MacroArgs",
   [
     "private_shape",
     "local_shape",
     "imported_default_shape",
     "imported_default_function",
     "local_default_function"
   ]}
]

kept_event_types = [
  :import,
  :require,
  :alias,
  :alias_expansion,
  :alias_reference,
  :imported_function,
  :imported_macro,
  :imported_quoted,
  :remote_function,
  :remote_macro,
  :local_function,
  :local_macro,
  :struct_expansion
]

internal_modules = [
  :elixir_def,
  :elixir_utils,
  :elixir_quote,
  :elixir_aliases,
  :elixir_import,
  Module,
  :erlang
]

event_type = fn
  {type, _meta, _mod, _name, _arity} when is_atom(type) -> type
  {type, _meta, _mod, _name, _arities} when is_atom(type) -> type
  {type, _meta, _name, _arity} when is_atom(type) -> type
  {type, _meta, _mod, _as, _opts} when is_atom(type) -> type
  {type, _meta, _module, _opts} when is_atom(type) -> type
  {type, _meta, _alias, _as, _alias_mod} when is_atom(type) -> type
  {type, _meta, _module} when is_atom(type) -> type
  {type, _meta, _as, _module} when is_atom(type) -> type
  {type, _module, _opts} when is_atom(type) -> type
  {type, _} when is_atom(type) -> type
  other when is_atom(other) -> other
  _ -> :unknown
end

is_internal? = fn
  {:remote_function, _meta, mod, _name, _arity} -> mod in internal_modules
  {:remote_macro, _meta, mod, _name, _arity} -> mod in internal_modules
  {:imported_function, _meta, mod, _name, _arity} -> mod in internal_modules
  {:imported_macro, _meta, mod, _name, _arity} -> mod in internal_modules
  _ -> false
end

summarize_outcome = fn
  {:ok, value} -> inspect(value, limit: :infinity)
  {:exception, class, message} -> "#{inspect(class)}: #{message}"
  {:caught, kind, reason} -> "#{kind}: #{reason}"
  other -> inspect(other)
end

probe_reports =
  Map.new(probes, fn {name, module, scenarios} ->
    rel = "#{fixtures_dir}/#{name}"
    source = File.read!(Path.join(HeringSpike.Runner.root(), rel))

    baseline =
      HeringSpike.Runner.run_case(rel, module, scenarios, :baseline, trace: true)

    instrumented =
      HeringSpike.Runner.run_case(rel, module, scenarios, :instrumented)

    base_by_scenario = Map.get(baseline.result, :scenarios, %{})
    inst_by_scenario = Map.get(instrumented.result, :scenarios, %{})

    trace_events =
      baseline.result
      |> Map.get(:trace_events, [])
      |> Enum.filter(fn event ->
        raw = event.event
        type = event_type.(raw)
        type in kept_event_types and not is_internal?.(raw)
      end)

    internal_count =
      length(Map.get(baseline.result, :trace_events, [])) - length(trace_events)

    scenarios_report =
      Map.new(scenarios, fn scenario ->
        b = Map.get(base_by_scenario, scenario, %{})
        i = Map.get(inst_by_scenario, scenario, %{})

        {scenario,
         %{
           original: %{
             outcome: summarize_outcome.(b[:outcome]),
             events: inspect(b[:events], limit: :infinity),
             counts: inspect(b[:counts], limit: :infinity)
           },
           instrumented: %{
             outcome: summarize_outcome.(i[:outcome]),
             events: inspect(i[:events], limit: :infinity),
             counts: inspect(i[:counts], limit: :infinity),
             unsupported: Enum.map(i[:unsupported] || [], &{&1["kind"], &1["line"], &1["column"], &1["reason"]}),
             completeness: i[:completeness],
             branch_condition_sites:
               (i[:sites] || [])
               |> Enum.filter(&(&1["kind"] in ["branch", "condition"]))
               |> Enum.map(&{&1["kind"], &1["line"], &1["column"], &1["outcome"]})
           },
           semantic_parity:
             b[:outcome] == i[:outcome] and b[:events] == i[:events] and
               b[:counts] == i[:counts]
         }}
      end)

    {name,
     %{
       module: module,
       source: source,
       trace_runtime: %{
         total_events: length(Map.get(baseline.result, :trace_events, [])),
         compiler_internal_events_excluded: internal_count,
         events: trace_events
       },
       scenarios: scenarios_report
     }}
  end)

alias_else = get_in(probe_reports, ["scope_leak_alias.ex", :scenarios, "alias_else", :semantic_parity])
import_unsupported = get_in(probe_reports, ["scope_leak_import.ex", :scenarios, "import_else", :instrumented, :unsupported]) || []

import_leaked? =
  Enum.any?(import_unsupported, fn {_kind, line, _col, _reason} -> line in [12, 26] end)

imported_op_failures =
  for {scenario, data} <- get_in(probe_reports, ["shadowed_imported_ops.ex", :scenarios]),
      scenario in ["and", "or", "andand", "oror"],
      data.semantic_parity == false do
    scenario
  end

local_op_failures =
  for {scenario, data} <- get_in(probe_reports, ["shadowed_local_ops.ex", :scenarios]),
      scenario in ["and", "or", "andand", "oror"],
      data.semantic_parity == false do
    scenario
  end

flags = %{
  alias_scope_leak_semantics: alias_else == false,
  import_scope_leak_in_other_arm: import_leaked?,
  imported_operator_shadowing_mismatch: Enum.sort(imported_op_failures),
  local_operator_shadowing_mismatch: Enum.sort(local_op_failures),
  qualified_if_unless_parity:
    Enum.all?(get_in(probe_reports, ["shadowed_qualified_if.ex", :scenarios]), fn {_s, d} ->
      d.semantic_parity
    end),
  imported_function_if_unless_parity:
    Enum.all?(get_in(probe_reports, ["shadowed_if_function.ex", :scenarios]), fn {_s, d} ->
      d.semantic_parity
    end),
  default_arity_parity:
    Enum.all?(
      Map.take(get_in(probe_reports, ["macro_args.ex", :scenarios]), [
        "imported_default_shape",
        "imported_default_function",
        "local_default_function"
      ]),
      fn {_s, d} -> d.semantic_parity end
    )
}

report = %{
  runtime: %{
    elixir: System.version(),
    otp_release: System.otp_release(),
    erts: to_string(:erlang.system_info(:version))
  },
  flags: flags,
  probes: probe_reports
}

json = report |> HeringSpike.JsonSafe.convert() |> JSON.encode!()

if out_path do
  File.mkdir_p!(Path.dirname(out_path))
  File.write!(out_path, json <> "\n")
end

IO.puts(JSON.encode!(HeringSpike.JsonSafe.convert(flags)))
