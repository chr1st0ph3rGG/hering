defmodule Hering.Instrumenter do
  @moduledoc """
  Source-AST instrumentation for Hering.

  The instrumenter parses Elixir source with column metadata, collects
  deterministic site inventories and rewrites supported decisions so each
  outcome records a hit in `Hering.Runtime` without changing program
  semantics.

  Supported in this milestone (WP03):

    * `if` with `do`/`else` -> branch outcomes `then`/`else` at the `if`
      operator span. The condition is evaluated once; only `false` and `nil`
      are falsy.
    * strict Boolean `and`/`or` -> branch outcomes `evaluated`/`skipped` at
      the operator span. The right operand is evaluated only on the path
      where the operator evaluates it, and a non-boolean left operand raises
      the same `BadBooleanError` as uninstrumented code.

  All other metrics are reported as unsupported in the canonical report for
  this milestone; they are not silently derived or omitted.
  """

  alias Hering.Site

  @branch_kind "branch"
  @unsupported_metrics [
    {"line", "line metric is not inventoried in WP03; reported unsupported"},
    {"statement", "statement metric is not inventoried in WP03; reported unsupported"},
    {"function", "function metric is not inventoried in WP03; reported unsupported"},
    {"condition", "condition metric is deferred to WP05; reported unsupported"}
  ]

  @type instrumented :: %{
          ast: Macro.t(),
          module: module(),
          sites: [map()],
          unsupported: [map()]
        }

  @doc """
  Instruments `source` for a run identified by `token`.

  `file` is the project-relative POSIX path used for site IDs and report
  entries. Returns the rewritten AST, the single defined module, the branch
  inventory (all counters at zero) and the unsupported metric entries.
  """
  @spec instrument(binary(), String.t(), String.t()) ::
          {:ok, instrumented()} | {:error, term()}
  def instrument(source, file, token)
      when is_binary(source) and is_binary(file) and is_binary(token) do
    with {:ok, ast} <- parse(source) do
      state = %{file: file, token: token, sites: [], seen: %{}}

      try do
        {instrumented_ast, state} = walk(ast, state)

        case module_names(instrumented_ast) do
          [module] ->
            {:ok,
             %{
               ast: instrumented_ast,
               module: module,
               sites: Enum.reverse(state.sites),
               unsupported: unsupported(file)
             }}

          [] ->
            {:error, :no_module_defined}

          modules ->
            {:error, {:multiple_modules, modules}}
        end
      rescue
        exception in ArgumentError ->
          {:error, {:instrumentation_error, Exception.message(exception)}}
      end
    end
  end

  defp parse(source) do
    case Code.string_to_quoted(source, columns: true) do
      {:ok, ast} -> {:ok, ast}
      {:error, {meta, message, token}} -> {:error, {:parse_error, meta, message, token}}
    end
  end

  defp unsupported(file) do
    Enum.map(@unsupported_metrics, fn {kind, reason} ->
      %{"file" => file, "line" => 1, "column" => 1, "kind" => kind, "reason" => reason}
    end)
  end

  # --- AST walk ---------------------------------------------------------

  # Do not instrument code that is not directly executable source:
  # quoted code, module attributes (compile-time), and guards/patterns.
  defp walk({:quote, _meta, _args} = node, state), do: {node, state}
  defp walk({:@, _meta, _args} = node, state), do: {node, state}
  defp walk({:when, _meta, _args} = node, state), do: {node, state}

  # `->` clauses: the left side holds patterns, guards or (in `cond`) a
  # condition expression; only the body is an instrumentable expression body.
  defp walk({:->, meta, [left, body]}, state) do
    {body, state} = walk(body, state)
    {{:->, meta, [left, body]}, state}
  end

  # `if cond, do: ..., else: ...`
  defp walk({:if, meta, [condition, clauses]} = node, state) when is_list(clauses) do
    if Keyword.keyword?(clauses) do
      {line, column} = location!(meta, "if")
      {condition, state} = walk(condition, state)
      {then_ast, state} = walk(Keyword.get(clauses, :do), state)
      {else_ast, state} = walk(Keyword.get(clauses, :else), state)

      {then_id, state} = add_site(state, line, column, "then")
      {else_id, state} = add_site(state, line, column, "else")

      variable = Macro.unique_var(:hering_cond, __MODULE__)

      rewritten =
        {:case, [line: line, column: column],
         [
           condition,
           [
             do: [
               {:->, [],
                [
                  [{:when, [], [variable, {:in, [], [variable, [false, nil]]}]}],
                  block(hit_call(state.token, else_id), else_ast)
                ]},
               {:->, [], [[{:_, [], nil}], block(hit_call(state.token, then_id), then_ast)]}
             ]
           ]
         ]}

      {rewritten, state}
    else
      walk_generic(node, state)
    end
  end

  # strict Boolean `and`
  defp walk({:and, meta, [left, right]}, state) do
    {line, column} = location!(meta, "and")
    {left, state} = walk(left, state)
    {right, state} = walk(right, state)

    {evaluated_id, state} = add_site(state, line, column, "evaluated")
    {skipped_id, state} = add_site(state, line, column, "skipped")

    variable = Macro.unique_var(:hering_left, __MODULE__)

    rewritten =
      case_rewrite(
        left,
        line,
        column,
        [
          {:->, [], [[true], block(hit_call(state.token, evaluated_id), right)]},
          {:->, [], [[false], block(hit_call(state.token, skipped_id), false)]},
          {:->, [], [[variable], bad_boolean_error(:and, variable)]}
        ]
      )

    {rewritten, state}
  end

  # strict Boolean `or`
  defp walk({:or, meta, [left, right]}, state) do
    {line, column} = location!(meta, "or")
    {left, state} = walk(left, state)
    {right, state} = walk(right, state)

    {evaluated_id, state} = add_site(state, line, column, "evaluated")
    {skipped_id, state} = add_site(state, line, column, "skipped")

    variable = Macro.unique_var(:hering_left, __MODULE__)

    rewritten =
      case_rewrite(
        left,
        line,
        column,
        [
          {:->, [], [[true], block(hit_call(state.token, skipped_id), true)]},
          {:->, [], [[false], block(hit_call(state.token, evaluated_id), right)]},
          {:->, [], [[variable], bad_boolean_error(:or, variable)]}
        ]
      )

    {rewritten, state}
  end

  # Function definitions: heads contain patterns, guards and default
  # arguments; only the body list is executable and traversed.
  defp walk({form, meta, [head, body]}, state)
       when form in [:def, :defp, :defmacro, :defmacrop] and is_list(body) do
    {body, state} = walk(body, state)
    {{form, meta, [head, body]}, state}
  end

  # Module definitions: the alias is not executable.
  defp walk({:defmodule, meta, [alias_ast, body]}, state) when is_list(body) do
    {body, state} = walk(body, state)
    {{:defmodule, meta, [alias_ast, body]}, state}
  end

  defp walk(node, state), do: walk_generic(node, state)

  defp walk_generic({form, meta, args}, state) when is_list(args) do
    {form, state} = walk(form, state)
    {args, state} = walk_list(args, state)
    {{form, meta, args}, state}
  end

  defp walk_generic({left, right}, state) do
    {left, state} = walk(left, state)
    {right, state} = walk(right, state)
    {{left, right}, state}
  end

  defp walk_generic(list, state) when is_list(list), do: walk_list(list, state)

  defp walk_generic(other, state), do: {other, state}

  defp walk_list(list, state) do
    {items, state} =
      Enum.reduce(list, {[], state}, fn item, {acc, state} ->
        {item, state} = walk(item, state)
        {[item | acc], state}
      end)

    {Enum.reverse(items), state}
  end

  # --- Generated code helpers -------------------------------------------

  defp case_rewrite(left, line, column, clauses) do
    {:case, [line: line, column: column], [left, [do: clauses]]}
  end

  defp block(first, second), do: {:__block__, [], [first, second]}

  defp hit_call(token, site_id) do
    {{:., [generated: true], [{:__aliases__, [generated: true], [:Hering, :Runtime]}, :hit]},
     [generated: true], [token, site_id]}
  end

  defp bad_boolean_error(operator, value) do
    exception =
      {{:., [generated: true],
        [{:__aliases__, [generated: true], [:BadBooleanError]}, :exception]}, [generated: true],
       [[{:term, value}, {:operator, operator}]]}

    {{:., [generated: true], [:erlang, :error]}, [generated: true], [exception]}
  end

  # --- Inventory and module helpers -------------------------------------

  defp location!(meta, construct) do
    line = Keyword.get(meta, :line)
    column = Keyword.get(meta, :column)

    if is_integer(line) and line > 0 and is_integer(column) and column > 0 do
      {line, column}
    else
      raise ArgumentError,
            "cannot instrument #{construct} without source line and column metadata"
    end
  end

  defp add_site(state, line, column, outcome) do
    base = Site.id(@branch_kind, state.file, line, column, outcome)
    ordinal = Map.get(state.seen, base, 0)
    id = Site.id(@branch_kind, state.file, line, column, outcome, ordinal)

    site = %{
      "id" => id,
      "file" => state.file,
      "line" => line,
      "column" => column,
      "kind" => @branch_kind,
      "outcome" => outcome,
      "hits" => 0
    }

    state = %{
      state
      | seen: Map.put(state.seen, base, ordinal + 1),
        sites: [site | state.sites]
    }

    {id, state}
  end

  defp module_names(ast) do
    ast
    |> collect_modules([])
    |> Enum.reverse()
  end

  defp collect_modules({:defmodule, _meta, [alias_ast, body]}, acc) do
    acc = [alias_to_module(alias_ast) | acc]
    collect_modules(body, acc)
  end

  defp collect_modules({form, _meta, args}, acc) when is_list(args) do
    acc = collect_modules(form, acc)
    Enum.reduce(args, acc, &collect_modules/2)
  end

  defp collect_modules({left, right}, acc) do
    acc = collect_modules(left, acc)
    collect_modules(right, acc)
  end

  defp collect_modules(list, acc) when is_list(list) do
    Enum.reduce(list, acc, &collect_modules/2)
  end

  defp collect_modules(_other, acc), do: acc

  defp alias_to_module({:__aliases__, _meta, parts}) do
    Module.concat(parts)
  end

  defp alias_to_module(atom) when is_atom(atom), do: atom
end
