defmodule Hering.Instrumenter do
  @moduledoc """
  Source-AST instrumentation and inventory for Hering.

  The instrumenter parses Elixir source twice: once as a plain quoted
  expression and once with `Code.string_to_quoted/2`'s `literal_encoder`
  option. Pairing both trees attaches the parser's token location to every
  literal (atoms, numbers, binaries, lists, tuples, maps, keyword keys)
  without changing evaluation, because the annotated literals are converted
  back into ordinary `__block__` literal wrappers before compilation.

  Supported in this milestone (WP04):

    * Function sites: one per `def`/`defp` clause, counted on clause entry
      before the body evaluates (so body errors still count the entry).
      Pattern heads, guards and default arguments are not instrumented.
    * Statement sites: one per explicitly written top-level expression of
      a sequential body: function clause bodies, `if` branch bodies, and
      `->` clause bodies (case/cond/fn/try/receive). Literal statements are
      counted. Generated code and pattern heads are never counted.
    * Line sites: one per source line that contains at least one statement
      site. The line site uses the leftmost statement column on that line and
      its hit count is derived (summed) from the statement sites on the line;
      it is never counted independently at runtime.
    * Branch sites for `if` (`then`/`else`) and strict Boolean `and`/`or`
      (`evaluated`/`skipped`), as introduced in WP03.

  Not yet supported (reported explicitly as `unsupported`, fail-closed):
  conditions (WP05), guard expressions, constructs whose bodies are macro
  DSL arguments rather than ordinary expressions (for example `with`), and
  macro definitions (`defmacro`/`defmacrop`), whose bodies run at compile
  time.
  """

  alias Hering.Site

  @unsupported_metrics [
    {"condition", "condition metric is deferred to WP05; reported unsupported"}
  ]

  @type instrumented :: %{
          ast: Macro.t(),
          module: module(),
          sites: [map()],
          unsupported: [map()]
        }

  @doc """
  Returns the canonical inventory for `source` as if it lived at the
  project-relative path `file`.

  All sites start with zero hits. Sites are sorted deterministically. An
  inventory is a map with `sites` and `unsupported` lists.
  """
  @spec inventory(binary(), String.t()) :: {:ok, map()} | {:error, term()}
  def inventory(source, file) when is_binary(source) and is_binary(file) do
    with {:ok, instrumented} <- instrument(source, file, "inventory") do
      {:ok,
       %{
         "sites" => sort_sites(instrumented.sites),
         "unsupported" => instrumented.unsupported
       }}
    end
  end

  @doc """
  Instruments `source` for a run identified by `token`.

  Returns the rewritten AST (still carrying internal literal annotations),
  the single defined module, the sorted site inventory and the unsupported
  metric entries.
  """
  @spec instrument(binary(), String.t(), String.t()) :: {:ok, instrumented()} | {:error, term()}
  def instrument(source, file, token)
      when is_binary(source) and is_binary(file) and is_binary(token) do
    with {:ok, ast} <- parse(source) do
      state = %{file: file, token: token, sites: [], seen: %{}}

      try do
        {instrumented_ast, state} = walk(ast, state)
        sites = state.sites |> Enum.reverse() |> add_line_sites() |> sort_sites()

        case module_names(instrumented_ast) do
          [module] ->
            {:ok,
             %{
               ast: instrumented_ast,
               module: module,
               sites: sites,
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

  @doc """
  Converts the annotated AST produced by `instrument/3` back into a
  compilable quoted expression.
  """
  @spec to_compilable(Macro.t()) :: Macro.t()
  def to_compilable(ast), do: untag(ast)

  # --- Parsing and literal annotation -----------------------------------

  defp parse(source) do
    with {:ok, plain} <- parse_once(source, []),
         {:ok, encoded} <- parse_once(source, literal_encoder: &encode_literal/2) do
      case annotate(plain, encoded) do
        {:ok, ast} -> {:ok, ast}
        {:error, reason} -> {:error, {:annotation_error, reason}}
      end
    end
  end

  defp parse_once(source, opts) do
    case Code.string_to_quoted(source, [columns: true] ++ opts) do
      {:ok, ast} -> {:ok, ast}
      {:error, {meta, message, token}} -> {:error, {:parse_error, meta, message, token}}
    end
  end

  defp encode_literal(literal, meta), do: {:ok, {:__block__, meta, [literal]}}

  defp annotate({:__block__, pmeta, pargs}, {:__block__, emeta, eargs})
       when is_list(pmeta) and is_list(emeta) and is_list(pargs) and is_list(eargs) do
    with {:ok, args} <- annotate_list(pargs, eargs) do
      {:ok, {:__block__, pmeta, args}}
    end
  end

  defp annotate(plain, {:__block__, emeta, [payload]}) when is_list(emeta) do
    with {:ok, inner} <- annotate(plain, payload) do
      {:ok, {:__hering_literal__, emeta, [inner]}}
    end
  end

  defp annotate({pk, pv}, {ek, ev}) do
    with {:ok, key} <- annotate_pair_key(pk, ek),
         {:ok, value} <- annotate(pv, ev) do
      {:ok, {key, value}}
    end
  end

  defp annotate({form, pmeta, pargs}, {eform, _emeta, eargs})
       when is_list(pargs) and is_list(eargs) do
    with {:ok, form} <- annotate(form, eform),
         {:ok, args} <- annotate_list(pargs, eargs) do
      {:ok, {form, pmeta, args}}
    end
  end

  defp annotate(pl, el) when is_list(pl) and is_list(el), do: annotate_list(pl, el)

  defp annotate(same, same), do: {:ok, same}

  defp annotate(plain, encoded), do: {:error, {:shape_mismatch, plain, encoded}}

  defp annotate_pair_key(pk, {:__block__, emeta, [payload]})
       when is_list(emeta) and not is_tuple(pk) and payload === pk do
    # Keyword keys and literal tuple/map keys stay raw in the AST so macros
    # like `def` and `if` keep seeing ordinary keyword lists.
    {:ok, pk}
  end

  defp annotate_pair_key(pk, ek), do: annotate(pk, ek)

  defp annotate_list(plain, encoded) when length(plain) == length(encoded) do
    plain
    |> Enum.zip(encoded)
    |> Enum.reduce_while({:ok, []}, fn {p, e}, {:ok, acc} ->
      case annotate(p, e) do
        {:ok, value} -> {:cont, {:ok, [value | acc]}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      error -> error
    end
  end

  defp annotate_list(plain, encoded) do
    {:error, {:length_mismatch, length(plain), length(encoded)}}
  end

  defp untag({:__hering_literal__, meta, [payload]}) do
    {:__block__, meta, [untag(payload)]}
  end

  defp untag({form, meta, args}) when is_list(args) do
    {untag(form), meta, Enum.map(args, &untag/1)}
  end

  defp untag({left, right}), do: {untag(left), untag(right)}
  defp untag(list) when is_list(list), do: Enum.map(list, &untag/1)
  defp untag(other), do: other

  # --- AST walk ---------------------------------------------------------

  defp walk({:__hering_literal__, _meta, _payload} = node, state), do: {node, state}

  # Do not instrument code that is not directly executable source:
  # quoted code, module attributes (compile-time) and guards/patterns.
  defp walk({:quote, _meta, _args} = node, state), do: {node, state}
  defp walk({:@, _meta, _args} = node, state), do: {node, state}
  defp walk({:when, _meta, _args} = node, state), do: {node, state}

  # Macro definitions run at compile time of their callers; not instrumented.
  defp walk({form, _meta, _args} = node, state) when form in [:defmacro, :defmacrop] do
    {node, state}
  end

  # `->` clauses: the left side holds patterns, guards or (in `cond`) a
  # condition expression; only the body is an instrumentable expression body.
  defp walk({:->, meta, [left, body]}, state) do
    {body, state} = walk_body(body, state)
    {{:->, meta, [left, body]}, state}
  end

  # `if cond, do: ..., else: ...`
  defp walk({:if, meta, [condition, clauses]}, state) when is_list(clauses) do
    if Keyword.keyword?(clauses) do
      {line, column} = location!(meta, "if")
      {condition, state} = walk(condition, state)

      {then_ast, state} =
        case Keyword.fetch(clauses, :do) do
          {:ok, value} -> walk_body(value, state)
          :error -> {nil, state}
        end

      {else_ast, state} =
        case Keyword.fetch(clauses, :else) do
          {:ok, value} -> walk_body(value, state)
          :error -> {nil, state}
        end

      {then_id, state} = add_site(state, "branch", line, column, "then")
      {else_id, state} = add_site(state, "branch", line, column, "else")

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
      walk_generic({:if, meta, [condition, clauses]}, state)
    end
  end

  # strict Boolean `and`
  defp walk({:and, meta, [left, right]}, state) do
    {line, column} = location!(meta, "and")
    {left, state} = walk(left, state)
    {right, state} = walk(right, state)

    {evaluated_id, state} = add_site(state, "branch", line, column, "evaluated")
    {skipped_id, state} = add_site(state, "branch", line, column, "skipped")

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

    {evaluated_id, state} = add_site(state, "branch", line, column, "evaluated")
    {skipped_id, state} = add_site(state, "branch", line, column, "skipped")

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
  # arguments; only the body is executable and traversed.
  defp walk({form, meta, [head, body]}, state)
       when form in [:def, :defp] and is_list(body) do
    if Keyword.keyword?(body) and Keyword.has_key?(body, :do) do
      {line, column} = location!(meta, Atom.to_string(form))
      {function_id, state} = add_site(state, "function", line, column, nil)

      {body, state} =
        Enum.map_reduce(body, state, fn
          {:do, do_expr}, state ->
            {do_expr, state} = walk_body(do_expr, state)
            {{:do, block(hit_call(state.token, function_id), do_expr)}, state}

          {key, value}, state ->
            {value, state} = walk(value, state)
            {{key, value}, state}
        end)

      {{form, meta, [head, body]}, state}
    else
      walk_generic({form, meta, [head, body]}, state)
    end
  end

  # Module definitions: the alias is not executable and the module body is
  # compile-time definitions, not a sequential runtime body.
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

  # --- Sequential bodies and statements ---------------------------------

  defp walk_body({:__block__, meta, exprs}, state) when is_list(exprs) do
    {exprs, state} = walk_statement_list(exprs, state)
    {{:__block__, meta, exprs}, state}
  end

  defp walk_body(expr, state), do: walk_statement(expr, state)

  defp walk_statement_list(exprs, state) do
    {items, state} =
      Enum.reduce(exprs, {[], state}, fn expr, {acc, state} ->
        {expr, state} = walk_statement(expr, state)
        {[expr | acc], state}
      end)

    {Enum.reverse(items), state}
  end

  defp walk_statement(expr, state) do
    if statement_candidate?(expr) do
      {line, column} = statement_location!(expr)
      {statement_id, state} = add_site(state, "statement", line, column, nil)
      {expr, state} = walk(expr, state)
      {block(hit_call(state.token, statement_id), expr), state}
    else
      walk(expr, state)
    end
  end

  defp statement_candidate?({:quote, _meta, _args}), do: false
  defp statement_candidate?({:@, _meta, _args}), do: false

  defp statement_candidate?({form, _meta, _args})
       when form in [:def, :defp, :defmacro, :defmacrop, :defmodule], do: false

  defp statement_candidate?(_other), do: true

  # A statement's span starts at the leftmost token of the expression.
  # Operator nodes carry the operator's position (e.g. `and` at column 10),
  # so the minimum over the expression and its sub-expressions gives the
  # actual start (e.g. `flag` at column 5). Lists have no own metadata and
  # therefore pick up the leftmost element's location the same way.
  defp statement_location!(expr) do
    case leftmost_location(expr) do
      {line, column} ->
        {line, column}

      nil ->
        raise ArgumentError,
              "cannot instrument statement without source location: #{inspect(expr, limit: 5)}"
    end
  end

  defp leftmost_location(node) do
    locations =
      [node_location(node) | Enum.map(child_nodes(node), &leftmost_location/1)]
      |> Enum.reject(&is_nil/1)

    case locations do
      [] -> nil
      list -> Enum.min(list)
    end
  end

  defp node_location({:__hering_literal__, meta, _payload}), do: meta_location(meta)
  defp node_location({_form, meta, _args}) when is_list(meta), do: meta_location(meta)
  defp node_location(_other), do: nil

  defp child_nodes({:__hering_literal__, _meta, _payload}), do: []
  defp child_nodes({form, _meta, args}) when is_list(args), do: [form | args]
  defp child_nodes({left, right}), do: [left, right]
  defp child_nodes(list) when is_list(list), do: list
  defp child_nodes(_other), do: []

  defp meta_location(meta) do
    line = Keyword.get(meta, :line)
    column = Keyword.get(meta, :column)

    if is_integer(line) and line > 0 and is_integer(column) and column > 0 do
      {line, column}
    else
      nil
    end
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

  # --- Inventory helpers ------------------------------------------------

  defp location!(meta, construct) do
    case meta_location(meta) do
      {line, column} ->
        {line, column}

      nil ->
        raise ArgumentError,
              "cannot instrument #{construct} without source line and column metadata"
    end
  end

  defp add_site(state, kind, line, column, outcome) do
    base = Site.id(kind, state.file, line, column, outcome)
    ordinal = Map.get(state.seen, base, 0)
    id = Site.id(kind, state.file, line, column, outcome, ordinal)

    site = %{
      "id" => id,
      "file" => state.file,
      "line" => line,
      "column" => column,
      "kind" => kind,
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

  defp add_line_sites(sites) do
    line_sites =
      sites
      |> Enum.filter(&(&1["kind"] == "statement"))
      |> Enum.group_by(&{&1["file"], &1["line"]})
      |> Enum.map(fn {{file, line}, statements} ->
        column = statements |> Enum.map(& &1["column"]) |> Enum.min()

        %{
          "id" => Site.id("line", file, line, column, nil),
          "file" => file,
          "line" => line,
          "column" => column,
          "kind" => "line",
          "outcome" => nil,
          "hits" => 0
        }
      end)

    sites ++ line_sites
  end

  defp sort_sites(sites) do
    Enum.sort_by(sites, fn site ->
      {site["file"], site["line"], site["column"], site["kind"], site["outcome"] || "",
       site["id"]}
    end)
  end

  defp unsupported(file) do
    Enum.map(@unsupported_metrics, fn {kind, reason} ->
      %{"file" => file, "line" => 1, "column" => 1, "kind" => kind, "reason" => reason}
    end)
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
    parts
    |> Enum.map(fn
      {:__hering_literal__, _meta, [atom]} -> atom
      part -> part
    end)
    |> Module.concat()
  end

  defp alias_to_module(atom) when is_atom(atom), do: atom
end
