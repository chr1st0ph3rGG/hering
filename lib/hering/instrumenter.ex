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

  Supported in this milestone (WP05) in addition to the above:

    * Decisions: `if`, `unless` (`then` = do-branch, `else` = else-branch),
      `case` (one `selected` branch site per clause at the clause arrow),
      `cond` (one `selected` branch site per clause), strict Boolean
      `and`/`or` and truthy `&&`/`||` (`evaluated`/`skipped` at the operator).
      Truthy operators preserve their truthy left value; strict-operand
      errors are preserved.
    * Conditions: each evaluated atomic predicate gets `true`/`false`
      condition sites. Predicates are the left/right operands of Boolean
      operators and the test of `if`/`unless`/`cond`. An operand that is
      itself a Boolean operator is not given a condition site; its inner
      operands carry them. A skipped operand gets no outcome. Strict `and`/
      `or` left operands record their boolean value and raise
      `BadBooleanError` without an outcome when non-boolean; right operands
      and `&&`/`||` operands record truthiness (`false`/`nil` are false).

  Not yet supported (reported explicitly as `unsupported`, fail-closed):
  `with` decisions (its body statements and nested supported decisions are
  still instrumented), guard expressions, and macro definitions
  (`defmacro`/`defmacrop`), whose bodies run at compile time.
  """

  alias Hering.Instrumentation.Context
  alias Hering.Site

  @definition_forms [:def, :defp, :defmacro, :defmacrop, :defmodule]
  @quote_option_keys [
    :unquote,
    :bind_quoted,
    :location,
    :context,
    :generated,
    :line,
    :column
  ]

  @type instrumented :: %{
          ast: Macro.t(),
          module: module(),
          modules: [module()],
          sites: [map()],
          unsupported: [map()],
          completeness: map()
        }

  @doc """
  Returns the canonical inventory for `source` as if it lived at the
  project-relative path `file`.

  All sites start with zero hits. Sites are sorted deterministically. An
  inventory is a map with `sites` and `unsupported` lists.
  """
  @spec inventory(binary(), String.t()) :: {:ok, map()} | {:error, term()}
  def inventory(source, file, opts \\ []) when is_binary(source) and is_binary(file) do
    with {:ok, instrumented} <- instrument(source, file, "inventory", opts) do
      {:ok,
       %{
         "sites" => sort_sites(instrumented.sites),
         "unsupported" => instrumented.unsupported,
         "completeness" => instrumented.completeness
       }}
    end
  end

  @doc """
  Instruments `source` for a run identified by `token`.

  Returns the rewritten AST (still carrying internal literal annotations),
  the single defined module, the sorted site inventory and the unsupported
  metric entries.
  """
  @spec instrument(binary(), String.t(), String.t(), keyword()) ::
          {:ok, instrumented()} | {:error, term()}
  def instrument(source, file, token, opts \\ [])
      when is_binary(source) and is_binary(file) and is_binary(token) do
    with {:ok, ast} <- parse(source) do
      state = %{
        file: file,
        token: token,
        sites: [],
        seen: %{},
        unsupported: [],
        context: Context.initial(ast, Keyword.get(opts, :module_index, %{})),
        unknown_metrics: MapSet.new(),
        tail: false
      }

      try do
        {instrumented_ast, state} = walk(ast, state)
        sites = state.sites |> Enum.reverse() |> add_line_sites() |> sort_sites()
        unsupported = state.unsupported |> Enum.reverse() |> sort_unsupported()
        completeness = build_completeness(state, unsupported)

        case module_names(instrumented_ast) do
          [] ->
            {:error, :no_module_defined}

          [module | _] = modules ->
            {:ok,
             %{
               ast: instrumented_ast,
               module: module,
               modules: modules,
               sites: sites,
               unsupported: unsupported,
               completeness: completeness
             }}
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

  # Annotated literals only carried parser metadata for span collection; the
  # compilable form is the plain literal again (wrappers break contexts such
  # as captures `&fun/1` and typespecs).
  defp untag({:__hering_literal__, _meta, [payload]}), do: untag(payload)

  defp untag({form, meta, args}) when is_list(args) do
    {untag(form), meta, Enum.map(args, &untag/1)}
  end

  defp untag({left, right}), do: {untag(left), untag(right)}
  defp untag(list) when is_list(list), do: Enum.map(list, &untag/1)
  defp untag(other), do: other

  # --- AST walk ---------------------------------------------------------

  # Literal wrappers normally wrap plain values, but tuple literals whose
  # elements are expressions (e.g. `{a && b, c}`) keep their element AST inside
  # the wrapper; walk those elements so nested decisions are instrumented.
  defp walk({:__hering_literal__, meta, [payload]}, state) do
    {payload, state} = walk_literal_payload(payload, state)
    {{:__hering_literal__, meta, [payload]}, state}
  end

  # Quoted code is data and is not a runtime site. Runtime `quote` expressions
  # do execute their `unquote`/`unquote_splicing` arguments when the quoted
  # AST is built, so active arguments are instrumented as normal expressions;
  # disabled unquotes and the rest of the quoted body remain untouched.
  # Quote option/binding evaluation is handled separately from body traversal.
  defp walk({:quote, meta, args} = node, state) do
    if is_list(args) do
      if Context.runtime?(state.context) do
        walk_runtime_quote(node, meta, args, state)
      else
        walk_compile_time_quote(node, meta, args, state)
      end
    else
      {node, state}
    end
  end

  defp walk({:@, _meta, args} = node, state) do
    state = Enum.reduce(args, state, &report_compile_time_quotes(&1, &2))
    {node, state}
  end

  defp walk({directive, _meta, _args} = node, state)
       when directive in [:alias, :import, :require] do
    context = Context.apply_directive(state.context, node)
    {node, %{state | context: context}}
  end

  defp walk({:use, meta, args} = node, state) when is_list(args) do
    state =
      state
      |> add_unsupported_at(
        "branch",
        meta,
        "macro expansion is not instrumented; call reported unsupported"
      )
      |> mark_unknown(["condition"])
      |> mark_scope_opaque()

    {node, state}
  end

  defp walk({:when, meta, _args} = node, state) do
    state =
      add_unsupported_at(
        state,
        "condition",
        meta,
        "guard expressions are not instrumented; reported unsupported"
      )

    {node, state}
  end

  # Macro definitions run at compile time of their callers; not instrumented.
  defp walk({form, meta, _args} = node, state) when form in [:defmacro, :defmacrop] do
    state =
      add_unsupported_at(
        state,
        "branch",
        meta,
        "macro definitions are not instrumented; reported unsupported"
      )

    {node, state}
  end

  # `->` clauses: the left side holds patterns, guards or (in `cond`) a
  # condition expression; only the body is an instrumentable expression body.
  defp walk({:->, meta, [left, body]}, state) do
    tail? = Map.get(state, :tail, false)
    state = %{state | tail: false}
    state = scan_guards(left, state)

    {body, state} =
      with_lexical_scope(%{state | tail: tail?}, fn state -> walk_body(body, state) end)

    {{:->, meta, [left, body]}, %{state | tail: false}}
  end

  # Anonymous functions establish their own tail-call scope.
  defp walk({:fn, meta, clauses}, state) when is_list(clauses) do
    state = %{state | tail: false}

    {clauses, state} =
      Enum.map_reduce(clauses, state, fn clause, state ->
        {clause, state} = walk(clause, %{state | tail: true})
        {clause, %{state | tail: false}}
      end)

    {{:fn, meta, clauses}, state}
  end

  # Sequential expression blocks propagate the parent's tail position to their
  # last expression; earlier expressions are not tail position.
  defp walk({:__block__, meta, exprs}, state) when is_list(exprs) do
    tail? = Map.get(state, :tail, false)
    state = %{state | tail: false}

    {exprs, state} =
      exprs
      |> Enum.with_index()
      |> Enum.map_reduce(state, fn {expr, index}, state ->
        expr_tail? = index == length(exprs) - 1 and tail?
        {expr, state} = walk(expr, %{state | tail: expr_tail?})
        {expr, %{state | tail: false}}
      end)

    {{:__block__, meta, exprs}, state}
  end

  # `if cond, do: ..., else: ...`
  defp walk({:if, meta, [condition, clauses]} = node, state) when is_list(clauses) do
    cond do
      not Context.runtime?(state.context) ->
        walk_compile_time_decision(node, state, "if")

      true ->
        case Context.classify_unqualified(state.context, :if, 2) do
          :kernel_macro ->
            if Keyword.keyword?(clauses) do
              walk_kernel_if(meta, condition, clauses, state)
            else
              walk_generic(node, state)
            end

          classification ->
            walk_unqualified_call(node, :if, meta, [condition, clauses], classification, state)
        end
    end
  end

  # `unless cond do ... else ... end`: "then" labels the do-branch, which
  # executes for falsy conditions; "else" labels the else-branch.
  defp walk({:unless, meta, [condition, clauses]} = node, state) when is_list(clauses) do
    cond do
      not Context.runtime?(state.context) ->
        walk_compile_time_decision(node, state, "unless")

      true ->
        case Context.classify_unqualified(state.context, :unless, 2) do
          :kernel_macro ->
            if Keyword.keyword?(clauses) do
              walk_kernel_unless(meta, condition, clauses, state)
            else
              walk_generic(node, state)
            end

          classification ->
            walk_unqualified_call(
              node,
              :unless,
              meta,
              [condition, clauses],
              classification,
              state
            )
        end
    end
  end

  defp walk({op, _meta, [_left, _right]} = node, %{context: %{mode: :module}} = state)
       when op in [:and, :or, :&&, :||] do
    walk_compile_time_decision(node, state, Atom.to_string(op))
  end

  defp walk({:case, _meta, _args} = node, %{context: %{mode: :module}} = state) do
    walk_compile_time_decision(node, state, "case")
  end

  defp walk({:cond, _meta, _args} = node, %{context: %{mode: :module}} = state) do
    walk_compile_time_decision(node, state, "cond")
  end

  defp walk({:with, _meta, _args} = node, %{context: %{mode: :module}} = state) do
    walk_compile_time_decision(node, state, "with")
  end

  defp walk({:try, _meta, _args} = node, %{context: %{mode: :module}} = state) do
    walk_compile_time_decision(node, state, "try")
  end

  defp walk({:receive, _meta, _args} = node, %{context: %{mode: :module}} = state) do
    walk_compile_time_decision(node, state, "receive")
  end

  defp walk({:for, _meta, _args} = node, %{context: %{mode: :module}} = state) do
    walk_compile_time_decision(node, state, "for")
  end

  # Boolean operators are resolved in the lexical context first. Local or
  # imported macros/functions shadow Kernel's operators and must never be
  # rewritten as Kernel decisions; unknown operator contexts fail closed.
  defp walk({op, meta, [left, right]} = node, state) when op in [:and, :or, :&&, :||] do
    if Context.runtime?(state.context) do
      case Context.classify_unqualified(state.context, op, 2) do
        :kernel_macro ->
          walk_boolean_operator(op, meta, left, right, state)

        classification ->
          walk_unqualified_call(node, op, meta, [left, right], classification, state)
      end
    else
      walk_compile_time_decision(node, state, Atom.to_string(op))
    end
  end

  # `value |> if(...)`, `value |> Kernel.if(...)`, and pipes into macros are
  # resolved before expansion. Known non-Kernel pipes remain ordinary
  # function calls; unknown macro targets leave the whole pipe untouched.
  defp walk({:|>, meta, [left, right]} = node, state) do
    if Context.runtime?(state.context) do
      walk_pipe(node, meta, left, right, state)
    else
      walk_compile_time_decision(node, state, "pipe")
    end
  end

  # `case subject do pattern -> body ... end`: one branch site per clause,
  # hit when the clause is selected (its body entered).
  defp walk({:case, meta, [subject, [do: clauses]]}, state) when is_list(clauses) do
    tail? = Map.get(state, :tail, false)
    state = %{state | tail: false}
    {subject, state} = walk(subject, %{state | tail: false})

    {clauses, state} =
      Enum.map_reduce(clauses, state, fn
        {:->, clause_meta, [patterns, body]}, state ->
          {line, column} = location!(clause_meta, "case clause")
          state = scan_guards(patterns, state)
          {clause_id, state} = add_site(state, "branch", line, column, "selected")

          {body, state} =
            with_lexical_scope(%{state | tail: tail?}, fn state ->
              walk_body(body, state)
            end)

          state = %{state | tail: false}

          {{:->, clause_meta, [patterns, block(hit_call(state.token, clause_id), body)]}, state}

        other, state ->
          {other, state}
      end)

    {{:case, meta, [subject, [do: clauses]]}, state}
  end

  # `cond do condition -> body ... end`: condition sites for atomic clause
  # conditions and one `selected` branch site per clause.
  defp walk({:cond, meta, [[do: clauses]]}, state) when is_list(clauses) do
    tail? = Map.get(state, :tail, false)
    state = %{state | tail: false}

    {clauses, state} =
      Enum.map_reduce(clauses, state, fn
        {:->, clause_meta, [[condition], body]}, state ->
          {line, column} = location!(clause_meta, "cond clause")
          state = %{state | tail: false}

          {{condition, clause_id, body}, state} =
            with_lexical_scope(state, fn state ->
              {cond_ids, state} = add_condition_sites(state, condition)
              {condition, state} = walk(condition, %{state | tail: false})

              condition = maybe_wrap_truthy(condition, cond_ids, line, column, state.token)

              {clause_id, state} = add_site(state, "branch", line, column, "selected")
              {body, state} = walk_body(body, %{state | tail: tail?})
              {{condition, clause_id, body}, %{state | tail: false}}
            end)

          {{:->, clause_meta, [[condition], block(hit_call(state.token, clause_id), body)]},
           state}

        other, state ->
          {other, state}
      end)

    {{:cond, meta, [[do: clauses]]}, state}
  end

  # `with` match decisions are not instrumented yet; reported fail-closed.
  # Body statements, else-clause bodies and nested supported decisions inside
  # its match expressions are still instrumented.
  defp walk({:with, meta, args}, state) when is_list(args) do
    {line, column} = location!(meta, "with")

    state =
      add_unsupported(
        state,
        "branch",
        line,
        column,
        "with/1 decisions are not instrumented in WP05; reported unsupported"
      )

    {args, state} =
      Enum.map_reduce(args, state, fn
        {:<-, clause_meta, [pattern, expr]}, state ->
          state = scan_guards(pattern, state)
          {expr, state} = walk(expr, state)
          {{:<-, clause_meta, [pattern, expr]}, state}

        {:=, clause_meta, [pattern, expr]}, state ->
          state = scan_guards(pattern, state)
          {expr, state} = walk(expr, state)
          {{:=, clause_meta, [pattern, expr]}, state}

        clauses, state when is_list(clauses) ->
          if Keyword.keyword?(clauses) do
            Enum.map_reduce(clauses, state, fn
              {:do, body}, state ->
                {body, state} =
                  with_lexical_scope(state, fn state -> walk_body(body, state) end)

                {{:do, body}, state}

              {key, value}, state ->
                {value, state} =
                  with_lexical_scope(state, fn state -> walk(value, state) end)

                {{key, value}, state}
            end)
          else
            walk(clauses, state)
          end

        other, state ->
          walk(other, state)
      end)

    {{:with, meta, args}, state}
  end

  # Function definitions: heads contain patterns, guards and default
  # arguments; only the body is executable and traversed.
  defp walk({form, meta, [head, body]}, state)
       when form in [:def, :defp] and is_list(body) do
    if Keyword.keyword?(body) and Keyword.has_key?(body, :do) do
      saved_scope = Context.scope_snapshot(state.context)
      state = %{state | context: Context.set_mode(state.context, :runtime)}
      {line, column} = location!(meta, Atom.to_string(form))
      state = scan_guards(head, state)
      {function_id, state} = add_site(state, "function", line, column, nil)

      {body, state} =
        Enum.map_reduce(body, state, fn
          {:do, do_expr}, state ->
            {do_expr, state} = walk_body(do_expr, %{state | tail: true})
            {{:do, block(hit_call(state.token, function_id), do_expr)}, %{state | tail: false}}

          {key, value}, state ->
            {value, state} = walk(value, %{state | tail: false})
            {{key, value}, state}
        end)

      state = %{state | context: Context.restore_scope(state.context, saved_scope)}
      {{form, meta, [head, body]}, state}
    else
      walk_generic({form, meta, [head, body]}, state)
    end
  end

  # Module definitions: the alias is not executable and the module body is
  # compile-time definitions, not a sequential runtime body.
  defp walk({:defmodule, meta, [alias_ast, body]}, state) when is_list(body) do
    parent_scope = Context.scope_snapshot(state.context)

    module_name =
      Context.definition_module(state.context, alias_ast) ||
        if is_atom(alias_ast), do: alias_ast, else: nil

    state =
      if is_atom(module_name) and not is_nil(module_name) do
        %{state | context: Context.enter_module(state.context, module_name)}
      else
        state
      end

    {body, state} = walk(body, state)
    state = %{state | context: Context.restore_scope(state.context, parent_scope)}
    {{:defmodule, meta, [alias_ast, body]}, state}
  end

  # Protocol definitions contain declarations only; implementations contain
  # ordinary function definitions and are instrumented like module bodies.
  defp walk({:defprotocol, meta, [alias_ast, body]}, state) when is_list(body) do
    {body, state} = walk(body, state)
    {{:defprotocol, meta, [alias_ast, body]}, state}
  end

  defp walk({:defimpl, meta, [proto_ast, opts, body]}, state)
       when is_list(opts) and is_list(body) do
    {body, state} = walk(body, state)
    {{:defimpl, meta, [proto_ast, opts, body]}, state}
  end

  # `try do ... rescue/catch/else/after ... end`: clause selection is not
  # instrumented; body statements and nested supported decisions still are.
  defp walk({:try, meta, [clauses]} = node, state) when is_list(clauses) do
    if Keyword.keyword?(clauses) do
      {line, column} = location!(meta, "try")

      state =
        add_unsupported(
          state,
          "branch",
          line,
          column,
          "try/rescue/catch clause selection is not instrumented; reported unsupported"
        )

      {clauses, state} =
        Enum.map_reduce(clauses, state, fn
          {:do, body}, state ->
            {body, state} =
              with_lexical_scope(state, fn state -> walk_body(body, state) end)

            {{:do, body}, state}

          {:after, body}, state ->
            {body, state} =
              with_lexical_scope(state, fn state -> walk_body(body, state) end)

            {{:after, body}, state}

          {key, value}, state ->
            {value, state} =
              with_lexical_scope(state, fn state -> walk(value, state) end)

            {{key, value}, state}
        end)

      {{:try, meta, [clauses]}, state}
    else
      walk_generic(node, state)
    end
  end

  # `receive do ... after ... end`: clause selection is not instrumented.
  defp walk({:receive, meta, [clauses]} = node, state) when is_list(clauses) do
    if Keyword.keyword?(clauses) do
      {line, column} = location!(meta, "receive")

      state =
        add_unsupported(
          state,
          "branch",
          line,
          column,
          "receive clause selection is not instrumented; reported unsupported"
        )

      {clauses, state} =
        Enum.map_reduce(clauses, state, fn {key, value}, state ->
          {value, state} =
            with_lexical_scope(state, fn state -> walk(value, state) end)

          {{key, value}, state}
        end)

      {{:receive, meta, [clauses]}, state}
    else
      walk_generic(node, state)
    end
  end

  # Comprehensions: filters and generated-body decisions are not instrumented.
  defp walk({:for, meta, args} = node, state) when is_list(args) do
    {line, column} = location!(meta, "for")

    state =
      add_unsupported(
        state,
        "branch",
        line,
        column,
        "for comprehensions are not instrumented; reported unsupported"
      )

    with_lexical_scope(state, fn state ->
      walk_generic(node, %{state | tail: false})
    end)
  end

  # Calls are resolved in lexical/compiler context: local/imported/loaded or
  # source-defined macros leave arguments untouched and are reported; unknown
  # external macro arguments are never traversed or rewritten.
  defp walk({name, meta, args} = node, state) when is_atom(name) and is_list(args) do
    classification = Context.classify_unqualified(state.context, name, length(args))
    walk_unqualified_call(node, name, meta, args, classification, state)
  end

  defp walk({{:., _dot_meta, [target, name]}, meta, args} = node, state)
       when is_atom(name) and is_list(args) do
    classification = Context.classify_remote(state.context, target, name, length(args))
    walk_remote_call(node, target, name, meta, args, classification, state)
  end

  defp walk(node, state), do: walk_generic(node, state)

  defp walk_kernel_if(meta, condition, clauses, state) do
    tail? = Map.get(state, :tail, false)
    state = %{state | tail: false}
    {line, column} = location!(meta, "if")
    {cond_ids, state} = add_condition_sites(state, condition)
    {condition, state} = walk(condition, %{state | tail: false})

    {then_ast, state} = walk_branch(clauses, :do, %{state | tail: tail?})
    state = %{state | tail: false}
    {else_ast, state} = walk_branch(clauses, :else, %{state | tail: tail?})
    state = %{state | tail: false}

    {then_id, state} = add_site(state, "branch", line, column, "then")
    {else_id, state} = add_site(state, "branch", line, column, "else")

    else_hits = branch_hits(else_id, cond_ids, false, state.token)
    then_hits = branch_hits(then_id, cond_ids, true, state.token)

    rewritten =
      {:case, [generated: true, line: line, column: column],
       [
         truthiness_case(condition),
         [
           do: [
             {:->, [generated: true], [[false], with_hits(else_hits, else_ast, state.token)]},
             {:->, [generated: true], [[true], with_hits(then_hits, then_ast, state.token)]}
           ]
         ]
       ]}

    {rewritten, state}
  end

  defp walk_kernel_unless(meta, condition, clauses, state) do
    tail? = Map.get(state, :tail, false)
    state = %{state | tail: false}
    {line, column} = location!(meta, "unless")
    {cond_ids, state} = add_condition_sites(state, condition)
    {condition, state} = walk(condition, %{state | tail: false})

    {do_ast, state} = walk_branch(clauses, :do, %{state | tail: tail?})
    state = %{state | tail: false}
    {else_ast, state} = walk_branch(clauses, :else, %{state | tail: tail?})
    state = %{state | tail: false}

    {then_id, state} = add_site(state, "branch", line, column, "then")
    {else_id, state} = add_site(state, "branch", line, column, "else")

    do_hits = branch_hits(then_id, cond_ids, false, state.token)
    else_hits = branch_hits(else_id, cond_ids, true, state.token)

    rewritten =
      {:case, [generated: true, line: line, column: column],
       [
         truthiness_case(condition),
         [
           do: [
             {:->, [generated: true], [[false], with_hits(do_hits, do_ast, state.token)]},
             {:->, [generated: true], [[true], with_hits(else_hits, else_ast, state.token)]}
           ]
         ]
       ]}

    {rewritten, state}
  end

  defp walk_compile_time_decision(node, state, construct) do
    meta = elem(node, 1)

    state =
      state
      |> add_unsupported_at(
        "branch",
        meta,
        "compile-time/module-level #{construct} is not runtime-instrumented; reported unsupported"
      )
      |> add_unsupported_at(
        "condition",
        meta,
        "compile-time/module-level #{construct} is not runtime-instrumented; reported unsupported"
      )

    with_lexical_scope(state, fn state ->
      walk_generic(node, %{state | tail: false})
    end)
  end

  defp walk_pipe(node, meta, left, right, state) do
    case pipe_target(state.context, right) do
      {:kernel_if, :if, right_meta, clauses} ->
        walk_kernel_if(right_meta, left, clauses, state)

      {:kernel_if, :unless, right_meta, clauses} ->
        walk_kernel_unless(right_meta, left, clauses, state)

      {:macro, right_meta} ->
        {node,
         state
         |> add_unsupported_at(
           "branch",
           right_meta,
           "macro expansion is not instrumented; call reported unsupported"
         )
         |> mark_unknown(["condition"])}

      {:unknown_macro, right_meta} ->
        mark_unknown_macro_call(node, right_meta, state)

      {:function, right_ast} ->
        {left, state} = walk(left, state)
        {right_ast, state} = walk_pipe_function_target(right_ast, state)
        {{:|>, meta, [left, right_ast]}, state}
    end
  end

  defp pipe_target(ctx, {name, meta, args}) when is_atom(name) and is_list(args) do
    arity = length(args) + 1
    classification = Context.classify_unqualified(ctx, name, arity)

    cond do
      classification == :opaque_scope ->
        {:unknown_macro, meta}

      classification == :kernel_macro and name in [:if, :unless] and length(args) == 1 and
          Keyword.keyword?(hd(args)) ->
        {:kernel_if, name, meta, hd(args)}

      classification == :kernel_macro ->
        {:macro, meta}

      classification in [:local_macro, :imported_macro] ->
        {:macro, meta}

      classification == :unknown_macro ->
        {:unknown_macro, meta}

      true ->
        {:function, {name, meta, args}}
    end
  end

  defp pipe_target(
         ctx,
         {{:., _dot_meta, [target, name]}, meta, args} = right
       )
       when is_atom(name) and is_list(args) do
    arity = length(args) + 1
    classification = Context.classify_remote(ctx, target, name, arity)

    cond do
      classification == :opaque_scope ->
        {:unknown_macro, meta}

      classification == :kernel_macro and name in [:if, :unless] and length(args) == 1 and
          Keyword.keyword?(hd(args)) ->
        {:kernel_if, name, meta, hd(args)}

      classification in [:remote_macro, :kernel_macro] ->
        {:macro, meta}

      classification == :unknown_macro ->
        {:unknown_macro, meta}

      true ->
        {:function, right}
    end
  end

  defp pipe_target(_ctx, right), do: {:function, right}

  defp walk_pipe_function_target({name, meta, args}, state)
       when is_atom(name) and is_list(args) do
    {args, state} = walk_list(args, state)
    {{name, meta, args}, state}
  end

  defp walk_pipe_function_target({{:., dot_meta, [target, name]}, meta, args}, state)
       when is_atom(name) and is_list(args) do
    {args, state} = walk_list(args, state)
    {{{:., dot_meta, [target, name]}, meta, args}, state}
  end

  defp walk_pipe_function_target(right, state), do: walk(right, state)

  defp walk_unqualified_call(
         node,
         _name,
         meta,
         _args,
         classification,
         state
       ) do
    cond do
      classification == :opaque_scope ->
        mark_opaque_call(node, meta, state)

      classification in [:local_macro, :imported_macro] ->
        state =
          state
          |> add_unsupported_at(
            "branch",
            meta,
            "macro expansion is not instrumented; call reported unsupported"
          )
          |> mark_unknown(["condition"])
          |> mark_scope_opaque()

        {node, state}

      classification == :unknown_macro ->
        mark_unknown_macro_call(node, meta, state)

      classification == :kernel_macro ->
        walk_generic(node, state)

      true ->
        walk_generic(node, state)
    end
  end

  defp walk_remote_call(
         node,
         _target,
         name,
         meta,
         args,
         classification,
         state
       ) do
    cond do
      classification == :opaque_scope ->
        mark_opaque_call(node, meta, state)

      classification == :kernel_macro and name in [:if, :unless] and length(args) == 2 and
          Keyword.keyword?(Enum.at(args, 1)) ->
        if name == :if do
          walk_kernel_if(meta, Enum.at(args, 0), Enum.at(args, 1), state)
        else
          walk_kernel_unless(meta, Enum.at(args, 0), Enum.at(args, 1), state)
        end

      classification == :kernel_macro and name in [:and, :or, :&&, :||] and length(args) == 2 ->
        walk_boolean_operator(
          name,
          meta,
          Enum.at(args, 0),
          Enum.at(args, 1),
          state
        )

      classification == :remote_macro ->
        state =
          state
          |> add_unsupported_at(
            "branch",
            meta,
            "macro expansion is not instrumented; call reported unsupported"
          )
          |> mark_unknown(["condition"])
          |> mark_scope_opaque()

        {node, state}

      classification == :unknown_macro ->
        mark_unknown_macro_call(node, meta, state)

      true ->
        walk_generic(node, state)
    end
  end

  defp mark_unknown_macro_call(node, meta, state) do
    reason = "unknown external macro call is not instrumented; arguments reported unsupported"

    state =
      state
      |> add_unsupported_at("branch", meta, reason)
      |> add_unsupported_at("condition", meta, reason)
      |> mark_unknown(["branch", "condition"])
      |> mark_scope_opaque()

    {node, state}
  end

  defp mark_opaque_call(node, meta, state) do
    reason = "lexical scope is uncertain after opaque expansion; call reported unsupported"

    state =
      state
      |> add_unsupported_at("branch", meta, reason)
      |> add_unsupported_at("condition", meta, reason)
      |> mark_unknown(["branch", "condition"])

    {node, state}
  end

  defp mark_scope_opaque(state) do
    %{state | context: Context.mark_opaque(state.context)}
  end

  defp walk_generic({form, meta, args}, state) when is_list(args) do
    state = %{state | tail: false}
    {form, state} = walk(form, state)
    {args, state} = walk_list(args, state)
    {{form, meta, args}, state}
  end

  defp walk_generic({left, right}, state) do
    state = %{state | tail: false}
    {left, state} = walk(left, state)
    {right, state} = walk(right, state)
    {{left, right}, state}
  end

  defp walk_generic(list, state) when is_list(list) do
    state = %{state | tail: false}
    walk_list(list, state)
  end

  defp walk_generic(other, state), do: {other, %{state | tail: false}}

  defp walk_list(list, state) do
    state = %{state | tail: false}

    {items, state} =
      Enum.reduce(list, {[], state}, fn item, {acc, state} ->
        {item, state} = walk(item, %{state | tail: false})
        {[item | acc], state}
      end)

    {Enum.reverse(items), state}
  end

  # --- Sequential bodies and statements ---------------------------------

  defp walk_body({:__block__, meta, exprs}, state) when is_list(exprs) do
    {exprs, state} = walk_statement_list(exprs, state)
    {{:__block__, meta, exprs}, %{state | tail: false}}
  end

  defp walk_body(expr, state) do
    {expr, state} = walk_statement(expr, state)
    {expr, %{state | tail: false}}
  end

  defp walk_statement_list(exprs, state) do
    inherit_tail? = Map.get(state, :tail, false)
    last_index = length(exprs) - 1
    state = %{state | tail: false}

    {items, state} =
      exprs
      |> Enum.with_index()
      |> Enum.reduce({[], state}, fn {expr, index}, {acc, state} ->
        tail? = index == last_index and inherit_tail?
        {expr, state} = walk_statement(expr, %{state | tail: tail?})
        {[expr | acc], %{state | tail: false}}
      end)

    {Enum.reverse(items), state}
  end

  defp walk_statement(expr, state) do
    tail? = Map.get(state, :tail, false)

    if statement_candidate?(expr) do
      {line, column} = statement_location!(expr)
      {statement_id, state} = add_site(state, "statement", line, column, nil)
      {expr, state} = walk(expr, %{state | tail: tail?})
      {block(hit_call(state.token, statement_id), expr), %{state | tail: false}}
    else
      {expr, state} = walk(expr, %{state | tail: tail?})
      {expr, %{state | tail: false}}
    end
  end

  defp statement_candidate?({:quote, _meta, _args}), do: false
  defp statement_candidate?({:@, _meta, _args}), do: false

  defp statement_candidate?({form, _meta, _args}) when form in @definition_forms, do: false

  defp statement_candidate?({form, _meta, _args})
       when form in [:alias, :import, :require, :use],
       do: false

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

  # strict Boolean `and` / `or`
  defp walk_boolean_operator(op, meta, left, right, state) when op in [:and, :or] do
    tail? = Map.get(state, :tail, false)
    state = %{state | tail: false}
    {line, column} = location!(meta, Atom.to_string(op))
    {left_cond, state} = add_condition_sites(state, left)
    {left, state} = walk(left, %{state | tail: false})

    {right_cond, state} =
      if tail? do
        {nil, add_tail_condition_unavailable(state, right)}
      else
        add_condition_sites(state, right)
      end

    {right, state} = walk(right, %{state | tail: tail?})
    state = %{state | tail: false}

    right =
      if tail? do
        right
      else
        maybe_wrap_truthy(right, right_cond, line, column, state.token)
      end

    {evaluated_id, state} = add_site(state, "branch", line, column, "evaluated")
    {skipped_id, state} = add_site(state, "branch", line, column, "skipped")

    variable = Macro.unique_var(:hering_left, __MODULE__)

    clauses =
      case op do
        :and ->
          [
            {:->, [generated: true],
             [
               [true],
               with_hits([left_cond_id(left_cond, true), evaluated_id], right, state.token)
             ]},
            {:->, [generated: true],
             [
               [false],
               with_hits([left_cond_id(left_cond, false), skipped_id], false, state.token)
             ]},
            {:->, [generated: true], [[variable], bad_boolean_error(:and, variable)]}
          ]

        :or ->
          [
            {:->, [generated: true],
             [
               [true],
               with_hits([left_cond_id(left_cond, true), skipped_id], true, state.token)
             ]},
            {:->, [generated: true],
             [
               [false],
               with_hits([left_cond_id(left_cond, false), evaluated_id], right, state.token)
             ]},
            {:->, [generated: true], [[variable], bad_boolean_error(:or, variable)]}
          ]
      end

    {case_rewrite(left, line, column, clauses), state}
  end

  # truthy `&&` / `||`
  defp walk_boolean_operator(op, meta, left, right, state) when op in [:&&, :||] do
    tail? = Map.get(state, :tail, false)
    state = %{state | tail: false}
    {line, column} = location!(meta, Atom.to_string(op))
    {left_cond, state} = add_condition_sites(state, left)
    {left, state} = walk(left, %{state | tail: false})

    {right_cond, state} =
      if tail? do
        {nil, add_tail_condition_unavailable(state, right)}
      else
        add_condition_sites(state, right)
      end

    {right, state} = walk(right, %{state | tail: tail?})
    state = %{state | tail: false}

    right =
      if tail? do
        right
      else
        maybe_wrap_truthy(right, right_cond, line, column, state.token)
      end

    {evaluated_id, state} = add_site(state, "branch", line, column, "evaluated")
    {skipped_id, state} = add_site(state, "branch", line, column, "skipped")

    case op do
      :&& ->
        variable = Macro.unique_var(:hering_left, __MODULE__)

        clauses = [
          {:->, [generated: true],
           [
             [false],
             with_hits([left_cond_id(left_cond, false), skipped_id], false, state.token)
           ]},
          {:->, [generated: true],
           [[nil], with_hits([left_cond_id(left_cond, false), skipped_id], nil, state.token)]},
          {:->, [generated: true],
           [
             [variable],
             with_hits([left_cond_id(left_cond, true), evaluated_id], right, state.token)
           ]}
        ]

        {case_rewrite(left, line, column, clauses), state}

      :|| ->
        left_var = Macro.unique_var(:hering_left, __MODULE__)

        rewritten =
          {:__block__, [generated: true],
           [
             {:=, [generated: true], [left_var, left]},
             {:case, [generated: true, line: line, column: column],
              [
                truthiness_case(left_var),
                [
                  do: [
                    {:->, [generated: true],
                     [
                       [false],
                       with_hits(
                         [left_cond_id(left_cond, false), evaluated_id],
                         right,
                         state.token
                       )
                     ]},
                    {:->, [generated: true],
                     [
                       [true],
                       with_hits(
                         [left_cond_id(left_cond, true), skipped_id],
                         left_var,
                         state.token
                       )
                     ]}
                  ]
                ]
              ]}
           ]}

        {rewritten, state}
    end
  end

  # --- Decision and condition helpers -----------------------------------

  defp with_lexical_scope(state, fun) do
    snapshot = Context.scope_snapshot(state.context)
    {result, state} = fun.(state)
    {result, %{state | context: Context.restore_scope(state.context, snapshot)}}
  end

  defp walk_branch(clauses, key, state) do
    case Keyword.fetch(clauses, key) do
      {:ok, value} ->
        with_lexical_scope(state, fn state -> walk_body(value, state) end)

      :error ->
        {nil, state}
    end
  end

  defp boolean_operator?({op, _meta, [_, _]}) when op in [:and, :or, :&&, :||], do: true
  defp boolean_operator?(_other), do: false

  # Adds `true`/`false` condition sites for an evaluated atomic predicate.
  # Returns nil when the operand is itself a Boolean operator: its own
  # operands carry the condition sites instead.
  defp add_condition_sites(state, operand) do
    if boolean_operator?(operand) do
      {nil, state}
    else
      {line, column} = statement_location!(operand)
      {true_id, state} = add_site(state, "condition", line, column, "true")
      {false_id, state} = add_site(state, "condition", line, column, "false")
      {{true_id, false_id}, state}
    end
  end

  defp left_cond_id(nil, _polarity), do: nil
  defp left_cond_id({true_id, _false_id}, true), do: true_id
  defp left_cond_id({_true_id, false_id}, false), do: false_id

  defp branch_hits(branch_id, nil, _polarity, _token), do: [branch_id]

  defp branch_hits(branch_id, cond_ids, polarity, _token) do
    [left_cond_id(cond_ids, polarity), branch_id]
  end

  defp add_tail_condition_unavailable(state, operand) do
    if boolean_operator?(operand) do
      state
    else
      {line, column} = statement_location!(operand)

      add_unsupported(
        state,
        "condition",
        line,
        column,
        "tail-position condition result is not instrumented; reported unsupported"
      )
    end
  end

  # Wraps an evaluated truthy predicate so its truthiness outcome is
  # recorded while the original value is returned unchanged.
  defp maybe_wrap_truthy(expr, nil, _line, _column, _token), do: expr

  defp maybe_wrap_truthy(expr, {true_id, false_id}, line, column, token) do
    variable = Macro.unique_var(:hering_truthy, __MODULE__)

    {:case, [generated: true, line: line, column: column],
     [
       expr,
       [
         do: [
           {:->, [generated: true], [[false], block(hit_call(token, false_id), false)]},
           {:->, [generated: true], [[nil], block(hit_call(token, false_id), nil)]},
           {:->, [generated: true], [[variable], block(hit_call(token, true_id), variable)]}
         ]
       ]
     ]}
  end

  defp with_hits(ids, expr, token) do
    ids
    |> Enum.reject(&is_nil/1)
    |> Enum.reverse()
    |> Enum.reduce(expr, fn id, acc -> block(hit_call(token, id), acc) end)
  end

  defp add_unsupported_at(state, kind, meta, reason) do
    {line, column} = location!(meta, kind)
    add_unsupported(state, kind, line, column, reason)
  end

  # Pattern/head regions that are skipped by the main walk are scanned for
  # guard expressions and compound default arguments, both unsupported.
  defp scan_guards({:when, meta, args}, state) do
    state =
      add_unsupported_at(
        state,
        "condition",
        meta,
        "guard expressions are not instrumented; reported unsupported"
      )

    Enum.reduce(args, state, &scan_guards/2)
  end

  defp scan_guards({:\\, _meta, [_param, default]}, state) do
    state =
      if pure_literal?(default) do
        state
      else
        {line, column} = statement_location!(default)

        add_unsupported(
          state,
          "statement",
          line,
          column,
          "default argument expressions are not instrumented; reported unsupported"
        )
      end

    scan_guards(default, state)
  end

  defp scan_guards({_form, _meta, args}, state) when is_list(args) do
    Enum.reduce(args, state, &scan_guards/2)
  end

  defp scan_guards({left, right}, state) do
    state = scan_guards(left, state)
    scan_guards(right, state)
  end

  defp scan_guards(list, state) when is_list(list), do: Enum.reduce(list, state, &scan_guards/2)
  defp scan_guards(_other, state), do: state

  defp pure_literal?({:__hering_literal__, _meta, [payload]}), do: pure_literal?(payload)
  defp pure_literal?(value) when is_atom(value) or is_number(value) or is_binary(value), do: true

  defp pure_literal?(list) when is_list(list) do
    Enum.all?(list, &pure_literal?/1)
  end

  defp pure_literal?({left, right}), do: pure_literal?(left) and pure_literal?(right)
  defp pure_literal?(_other), do: false

  defp walk_literal_payload(payload, state) when is_tuple(payload) do
    {items, state} = payload |> Tuple.to_list() |> walk_list(state)
    {List.to_tuple(items), state}
  end

  defp walk_literal_payload(payload, state) when is_list(payload) do
    walk_list(payload, state)
  end

  defp walk_literal_payload(payload, state), do: {payload, state}

  # --- Generated code helpers -------------------------------------------

  defp truthiness_case(condition) do
    {:case, [generated: true],
     [
       condition,
       [
         do: [
           {:->, [generated: true], [[false], false]},
           {:->, [generated: true], [[nil], false]},
           {:->, [generated: true], [[{:_, [], nil}], true]}
         ]
       ]
     ]}
  end

  defp case_rewrite(left, line, column, clauses) do
    {:case, [generated: true, line: line, column: column], [left, [do: clauses]]}
  end

  defp block(first, second), do: {:__block__, [], [first, second]}

  defp hit_call(token, site_id) do
    {{:., [generated: true], [Hering.Runtime, :record]}, [generated: true], [token, site_id]}
  end

  defp bad_boolean_error(operator, value) do
    exception =
      {{:., [generated: true], [BadBooleanError, :exception]}, [generated: true],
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

  defp add_unsupported(state, kind, line, column, reason) do
    entry = %{
      "file" => state.file,
      "line" => line,
      "column" => column,
      "kind" => kind,
      "reason" => reason
    }

    %{state | unsupported: [entry | state.unsupported]}
  end

  defp mark_unknown(state, metrics) do
    %{state | unknown_metrics: Enum.reduce(metrics, state.unknown_metrics, &MapSet.put(&2, &1))}
  end

  defp build_completeness(state, unsupported) do
    metrics = ~w(line statement function branch condition)

    Map.new(metrics, fn metric ->
      unsupported_kinds =
        case metric do
          "line" -> ["line", "statement"]
          other -> [other]
        end

      value =
        cond do
          MapSet.member?(state.unknown_metrics, metric) ->
            "unknown"

          Enum.any?(unsupported, fn entry -> entry["kind"] in unsupported_kinds end) ->
            "incomplete"

          true ->
            "complete"
        end

      {metric, value}
    end)
  end

  defp sort_unsupported(entries) do
    Enum.sort_by(entries, fn entry ->
      {entry["file"], entry["line"], entry["column"], entry["kind"], entry["reason"]}
    end)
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

  defp module_names(ast) do
    ast
    |> collect_modules([], nil)
    |> Enum.reverse()
  end

  defp collect_modules({:defmodule, _meta, [alias_ast, body]}, acc, parent) do
    name = alias_to_module(alias_ast, parent)
    acc = [name | acc]
    collect_modules(body, acc, name)
  end

  defp collect_modules({:defprotocol, _meta, [alias_ast, body]}, acc, parent) do
    name = alias_to_module(alias_ast, parent)
    acc = [name | acc]
    collect_modules(body, acc, name)
  end

  defp collect_modules({:quote, _meta, _args}, acc, _parent), do: acc

  defp collect_modules({:defimpl, _meta, [proto_ast, opts, body]}, acc, parent) do
    protocol = alias_to_module(proto_ast, parent)
    types = opts |> Keyword.get(:for, []) |> unwrap_impl_types()

    impl_modules =
      Enum.map(types, fn type_ast ->
        impl = Module.concat([protocol, alias_to_module(type_ast, parent)])
        impl
      end)

    acc = Enum.reduce(impl_modules, acc, fn name, acc -> [name | acc] end)
    collect_modules(body, acc, List.first(impl_modules))
  end

  defp collect_modules({form, _meta, args}, acc, parent) when is_list(args) do
    acc = collect_modules(form, acc, parent)
    Enum.reduce(args, acc, &collect_modules(&1, &2, parent))
  end

  defp collect_modules({left, right}, acc, parent) do
    acc = collect_modules(left, acc, parent)
    collect_modules(right, acc, parent)
  end

  defp collect_modules(list, acc, parent) when is_list(list) do
    Enum.reduce(list, acc, &collect_modules(&1, &2, parent))
  end

  defp collect_modules(_other, acc, _parent), do: acc

  defp unwrap_impl_types({:__hering_literal__, _meta, [payload]}),
    do: unwrap_impl_types(payload)

  defp unwrap_impl_types(list) when is_list(list), do: list
  defp unwrap_impl_types(single), do: [single]

  defp alias_to_module({:__aliases__, _meta, parts}, parent) do
    parts =
      Enum.map(parts, fn
        {:__hering_literal__, _meta, [atom]} -> atom
        part -> part
      end)

    cond do
      parent == nil -> Module.concat(parts)
      List.first(parts) == :"Elixir" -> Module.concat(parts)
      true -> Module.concat([parent | parts])
    end
  end

  defp alias_to_module(atom, _parent) when is_atom(atom), do: atom

  defp walk_runtime_quote(node, meta, args, state) do
    case parse_quote_shape(args) do
      {:ok, shape} ->
        case parse_quote_options(shape.options) do
          {:ok, options} ->
            snapshot = Context.scope_snapshot(state.context)
            {args, state} = walk_quote_args(shape, options, state)

            state = %{
              state
              | context: Context.restore_scope(state.context, snapshot),
                tail: false
            }

            {{:quote, meta, args}, state}

          :error ->
            mark_quote_options_unknown(node, meta, state)
        end

      :error ->
        mark_quote_options_unknown(node, meta, state)
    end
  end

  defp walk_compile_time_quote(node, meta, args, state) do
    {node, compile_time_quote_state(meta, args, state)}
  end

  defp compile_time_quote_state(meta, args, state) do
    case parse_quote_shape(args) do
      {:ok, shape} ->
        case parse_quote_options(shape.options) do
          {:ok, options} ->
            if quote_has_compile_time_execution?(shape, options) do
              reason =
                "compile-time quote evaluation is not runtime-instrumented; reported unsupported"

              state
              |> add_unsupported_at("branch", meta, reason)
              |> add_unsupported_at("condition", meta, reason)
            else
              state
            end

          :error ->
            unknown_quote_options_state(meta, state)
        end

      :error ->
        unknown_quote_options_state(meta, state)
    end
  end

  defp report_compile_time_quotes({:quote, meta, args}, state) when is_list(args) do
    compile_time_quote_state(meta, args, state)
  end

  defp report_compile_time_quotes({:quote, _meta, _args}, state), do: state

  defp report_compile_time_quotes({form, _meta, args}, state) when is_list(args) do
    state = report_compile_time_quotes(form, state)
    Enum.reduce(args, state, &report_compile_time_quotes/2)
  end

  defp report_compile_time_quotes({left, right}, state) do
    state = report_compile_time_quotes(left, state)
    report_compile_time_quotes(right, state)
  end

  defp report_compile_time_quotes(list, state) when is_list(list) do
    Enum.reduce(list, state, &report_compile_time_quotes/2)
  end

  defp report_compile_time_quotes(_other, state), do: state

  defp mark_quote_options_unknown(node, meta, state) do
    {node, unknown_quote_options_state(meta, state)}
  end

  defp unknown_quote_options_state(meta, state) do
    reason =
      "quote options cannot be resolved without expanding modules or macros; reported unsupported"

    state
    |> add_unsupported_at("branch", meta, reason)
    |> add_unsupported_at("condition", meta, reason)
    |> mark_unknown(["branch", "condition"])
  end

  defp parse_quote_shape([single]) when is_list(single) do
    if keyword_pairs?(single) and Keyword.has_key?(single, :do) do
      options = Enum.reject(single, fn {key, _value} -> key == :do end)

      if valid_quote_option_keys?(options) do
        {:ok,
         %{
           kind: :single,
           list: single,
           options: options,
           body: Keyword.fetch!(single, :do)
         }}
      else
        :error
      end
    else
      :error
    end
  end

  defp parse_quote_shape([options, body]) when is_list(options) and is_list(body) do
    if keyword_pairs?(options) and keyword_pairs?(body) and valid_quote_option_keys?(options) and
         Keyword.has_key?(body, :do) and Enum.all?(body, fn {key, _value} -> key == :do end) do
      {:ok,
       %{
         kind: :two,
         options_list: options,
         body_list: body,
         options: options,
         body: Keyword.fetch!(body, :do)
       }}
    else
      :error
    end
  end

  defp parse_quote_shape(_args), do: :error

  defp keyword_pairs?([]), do: true

  defp keyword_pairs?(list) when is_list(list) do
    Enum.all?(list, fn
      {key, _value} when is_atom(key) -> true
      _other -> false
    end)
  end

  defp valid_quote_option_keys?(pairs) do
    Enum.all?(pairs, fn {key, _value} -> key in @quote_option_keys end)
  end

  defp parse_quote_options(option_pairs) do
    option_pairs
    |> Enum.reduce_while(
      {:ok, %{unquote: :default, bind_quoted?: false}},
      fn
        {:unquote, value}, {:ok, options} ->
          case quote_boolean_literal(value) do
            {:ok, boolean} -> {:cont, {:ok, %{options | unquote: boolean}}}
            :error -> {:halt, :error}
          end

        {:bind_quoted, value}, {:ok, options} ->
          if valid_bind_quoted?(value) do
            {:cont, {:ok, %{options | bind_quoted?: true}}}
          else
            {:halt, :error}
          end

        {key, _value}, {:ok, options} when key in @quote_option_keys ->
          {:cont, {:ok, options}}

        _pair, _acc ->
          {:halt, :error}
      end
    )
    |> case do
      {:ok, options} ->
        cond do
          options.bind_quoted? and options.unquote == true ->
            :error

          options.bind_quoted? ->
            {:ok, %{options | unquote: false}}

          options.unquote == :default ->
            {:ok, %{options | unquote: true}}

          true ->
            {:ok, options}
        end

      :error ->
        :error
    end
  end

  defp quote_boolean_literal(value) do
    case unwrap_hering_literal(value) do
      true -> {:ok, true}
      false -> {:ok, false}
      _other -> :error
    end
  end

  defp valid_bind_quoted?(value) do
    case unwrap_hering_literal(value) do
      list when is_list(list) -> keyword_pairs?(list)
      _other -> false
    end
  end

  defp unwrap_hering_literal({:__hering_literal__, _meta, [payload]}) do
    unwrap_hering_literal(payload)
  end

  defp unwrap_hering_literal(other), do: other

  defp walk_quote_args(%{kind: :single, list: list}, options, state) do
    {list, state} =
      Enum.map_reduce(list, state, fn
        {:do, body} = pair, state ->
          if options.unquote do
            {body, state} = walk_quoted(body, state)
            {{:do, body}, state}
          else
            {pair, state}
          end

        {:bind_quoted, value}, state ->
          {value, state} = walk_bind_quoted_value(value, state)
          {{:bind_quoted, value}, state}

        pair, state ->
          {pair, state}
      end)

    {[list], state}
  end

  defp walk_quote_args(
         %{kind: :two, options_list: option_pairs, body_list: body_pairs},
         options,
         state
       ) do
    {option_pairs, state} = walk_quote_option_pairs(option_pairs, state)

    {body_pairs, state} =
      if options.unquote do
        Enum.map_reduce(body_pairs, state, fn {key, body}, state ->
          {body, state} = walk_quoted(body, state)
          {{key, body}, state}
        end)
      else
        {body_pairs, state}
      end

    {[option_pairs, body_pairs], state}
  end

  defp walk_quote_option_pairs(option_pairs, state) do
    Enum.map_reduce(option_pairs, state, fn
      {:bind_quoted, value}, state ->
        {value, state} = walk_bind_quoted_value(value, state)
        {{:bind_quoted, value}, state}

      pair, state ->
        {pair, state}
    end)
  end

  defp walk_bind_quoted_value({:__hering_literal__, meta, [payload]}, state) do
    {payload, state} = walk_bind_quoted_value(payload, state)
    {{:__hering_literal__, meta, [payload]}, state}
  end

  defp walk_bind_quoted_value(list, state) when is_list(list) do
    Enum.map_reduce(list, state, fn {name, expression}, state ->
      {expression, state} = walk(expression, %{state | tail: false})
      {{name, expression}, state}
    end)
  end

  defp quote_has_compile_time_execution?(shape, options) do
    options.bind_quoted? or (options.unquote and has_active_unquote?(shape.body))
  end

  defp has_active_unquote?({:unquote, _meta, [_expr]}), do: true
  defp has_active_unquote?({:unquote_splicing, _meta, [_expr]}), do: true
  defp has_active_unquote?({:quote, _meta, _args}), do: false

  defp has_active_unquote?({form, _meta, args}) when is_list(args) do
    has_active_unquote?(form) or Enum.any?(args, &has_active_unquote?/1)
  end

  defp has_active_unquote?({left, right}) do
    has_active_unquote?(left) or has_active_unquote?(right)
  end

  defp has_active_unquote?(list) when is_list(list) do
    Enum.any?(list, &has_active_unquote?/1)
  end

  defp has_active_unquote?(_other), do: false

  defp walk_quoted({:unquote, meta, [expr]}, state) do
    {expr, state} = walk_statement(expr, %{state | tail: false})
    {{:unquote, meta, [expr]}, state}
  end

  defp walk_quoted({:unquote_splicing, meta, [expr]}, state) do
    {expr, state} = walk_statement(expr, %{state | tail: false})
    {{:unquote_splicing, meta, [expr]}, state}
  end

  defp walk_quoted({:quote, _meta, _args} = node, state), do: {node, state}

  defp walk_quoted({form, meta, args}, state) when is_list(args) do
    {form, state} = walk_quoted(form, state)
    {args, state} = map_walk_quoted(args, state)
    {{form, meta, args}, state}
  end

  defp walk_quoted({left, right}, state) do
    {left, state} = walk_quoted(left, state)
    {right, state} = walk_quoted(right, state)
    {{left, right}, state}
  end

  defp walk_quoted(list, state) when is_list(list), do: map_walk_quoted(list, state)
  defp walk_quoted(other, state), do: {other, state}

  defp map_walk_quoted(items, state) do
    {items, state} =
      Enum.map_reduce(items, state, fn item, state -> walk_quoted(item, state) end)

    {items, state}
  end
end
