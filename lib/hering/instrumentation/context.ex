defmodule Hering.Instrumentation.Context do
  @moduledoc """
  Lexical/compiler context tracking for source instrumentation.

  The instrumenter walks AST before macro expansion. This module keeps the
  small, verifiable part of the compiler's lexical context needed for safe
  rewriting: module definitions in the source, local/public function and macro
  definitions with default-arity expansion, aliases, requires and imports.
  Calls that cannot be resolved to a local, imported, loaded or source-defined
  macro/function are classified conservatively; callers leave unknown external
  macro arguments untouched and report them explicitly.
  """

  @type module_info :: %{
          public_macros: MapSet.t({atom(), non_neg_integer()}),
          private_macros: MapSet.t({atom(), non_neg_integer()}),
          public_functions: MapSet.t({atom(), non_neg_integer()}),
          private_functions: MapSet.t({atom(), non_neg_integer()})
        }

  @type scope :: %{
          modules: %{optional(module()) => module_info()},
          current_module: module() | nil,
          aliases: %{optional(atom()) => module()},
          requires: MapSet.t(module()),
          imports: [map()],
          opaque: boolean()
        }

  @spec initial(Macro.t(), map()) :: map()
  def initial(ast, extra_modules \\ %{}) do
    %{
      modules: Map.merge(extra_modules, index(ast)),
      current_module: nil,
      aliases: %{},
      requires: MapSet.new(),
      imports: [],
      opaque: false,
      mode: :module,
      previous: nil
    }
  end

  @spec enter_module(map(), module()) :: map()
  def enter_module(ctx, module) do
    %{
      ctx
      | current_module: module,
        mode: :module,
        previous: ctx
    }
  end

  @spec leave_module(map()) :: map()
  def leave_module(%{previous: nil}), do: %{current_module: nil}

  def leave_module(%{previous: previous}) do
    previous
  end

  @spec set_mode(map(), :module | :runtime) :: map()
  def set_mode(ctx, mode), do: %{ctx | mode: mode}

  @spec runtime?(map()) :: boolean()
  def runtime?(ctx), do: ctx.mode == :runtime

  @spec scope_snapshot(map()) :: map()
  def scope_snapshot(ctx) do
    Map.take(ctx, [:current_module, :aliases, :requires, :imports, :mode, :opaque, :previous])
  end

  @spec restore_scope(map(), map()) :: map()
  def restore_scope(ctx, snapshot), do: Map.merge(ctx, snapshot)

  @spec mark_opaque(map()) :: map()
  def mark_opaque(ctx), do: %{ctx | opaque: true}

  @spec opaque?(map()) :: boolean()
  def opaque?(ctx), do: Map.get(ctx, :opaque, false)

  @spec resolve_module(map(), Macro.t()) :: module() | :unknown
  def resolve_module(ctx, ast) do
    case unwrap_block(ast) do
      {:__aliases__, _meta, parts} ->
        atoms = Enum.map(parts, &unwrap_literal/1)

        case Enum.all?(atoms, &is_atom/1) do
          true -> resolve_alias_parts(ctx, atoms)
          false -> :unknown
        end

      {:__MODULE__, _meta, _args} ->
        ctx.current_module || :unknown

      atom when is_atom(atom) ->
        if atom in [nil, true, false], do: :unknown, else: atom

      _ ->
        :unknown
    end
  end

  @spec definition_module(map(), Macro.t()) :: module() | nil
  def definition_module(ctx, ast) do
    case unwrap_block(ast) do
      {:__aliases__, _meta, parts} ->
        atoms = Enum.map(parts, &unwrap_literal/1)

        if Enum.all?(atoms, &is_atom/1) do
          relative_definition(ctx.current_module, atoms)
        else
          nil
        end

      {:__MODULE__, _meta, _args} ->
        ctx.current_module

      _ ->
        nil
    end
  end

  @spec apply_directive(map(), Macro.t()) :: map()
  def apply_directive(ctx, {:alias, _meta, args}) when is_list(args) do
    case args do
      [target | rest] ->
        opts = keyword_opts(rest)

        case grouped_modules(ctx, target) do
          {:ok, modules} ->
            Enum.reduce(modules, ctx, fn module, ctx ->
              put_alias(ctx, module, module_last_name(module))
            end)

          :error ->
            apply_alias(ctx, target, opts)
        end

      _ ->
        ctx
    end
  end

  def apply_directive(ctx, {:require, _meta, args}) when is_list(args) do
    case args do
      [target | rest] ->
        opts = keyword_opts(rest)

        case grouped_modules(ctx, target) do
          {:ok, modules} ->
            Enum.reduce(modules, ctx, fn module, ctx ->
              %{ctx | requires: MapSet.put(ctx.requires, module)}
            end)

          :error ->
            apply_require(ctx, target, opts)
        end

      _ ->
        ctx
    end
  end

  def apply_directive(ctx, {:import, _meta, args}) when is_list(args) do
    case args do
      [target | rest] ->
        opts = keyword_opts(rest)
        only = parse_filter(Keyword.get(opts, :only))
        except = parse_filter(Keyword.get(opts, :except))

        case grouped_modules(ctx, target) do
          {:ok, modules} ->
            Enum.reduce(modules, ctx, fn module, ctx ->
              add_import(ctx, module, only, except)
            end)

          :error ->
            resolved = resolve_module(ctx, target)

            module =
              if is_atom(resolved) and resolved != :unknown, do: resolved, else: :unknown

            add_import(ctx, module, only, except)
        end

      _ ->
        ctx
    end
  end

  def apply_directive(ctx, _other), do: ctx

  defp apply_alias(ctx, target, opts) do
    resolved = resolve_module(ctx, target)

    alias_name =
      case Keyword.get(opts, :as) do
        nil -> target |> alias_parts() |> List.last()
        as_ast -> as_ast |> alias_parts() |> List.last()
      end

    put_alias(ctx, resolved, alias_name)
  end

  defp put_alias(ctx, resolved, alias_name)
       when is_atom(resolved) and resolved != :unknown and is_atom(alias_name) and
              alias_name not in [nil, true, false] do
    put_in(ctx.aliases[alias_name], resolved)
  end

  defp put_alias(ctx, _resolved, _alias_name), do: ctx

  defp apply_require(ctx, target, opts) do
    resolved = resolve_module(ctx, target)

    if is_atom(resolved) and resolved != :unknown do
      ctx = %{ctx | requires: MapSet.put(ctx.requires, resolved)}

      case Keyword.get(opts, :as) do
        nil ->
          ctx

        as_ast ->
          alias_name = as_ast |> alias_parts() |> List.last()
          if is_atom(alias_name), do: put_in(ctx.aliases[alias_name], resolved), else: ctx
      end
    else
      ctx
    end
  end

  defp add_import(ctx, module, only, except) do
    import = %{module: module, only: only, except: except}

    imports =
      if module == :unknown do
        ctx.imports
      else
        Enum.reject(ctx.imports, &(&1.module == module))
      end

    %{ctx | imports: [import | imports]}
  end

  defp grouped_modules(ctx, ast) do
    case unwrap_block(ast) do
      {{:., _dot_meta, [base, :{}]}, _meta, entries} when is_list(entries) ->
        case resolve_module(ctx, base) do
          base_module when is_atom(base_module) and base_module != :unknown ->
            modules = Enum.map(entries, &grouped_child_module(base_module, &1))

            if Enum.all?(modules, &(is_atom(&1) and &1 != :unknown)) do
              {:ok, modules}
            else
              :error
            end

          _ ->
            :error
        end

      _ ->
        :error
    end
  end

  defp grouped_child_module(base_module, {:__aliases__, _meta, parts}) do
    atoms = Enum.map(parts, &unwrap_literal/1)

    if atoms != [] and Enum.all?(atoms, &is_atom/1) do
      Module.concat([base_module | atoms])
    else
      :unknown
    end
  end

  defp grouped_child_module(_base_module, _entry), do: :unknown

  defp module_last_name(module) do
    module |> Module.split() |> List.last() |> String.to_atom()
  end

  @spec classify_unqualified(map(), atom(), non_neg_integer()) :: atom()
  def classify_unqualified(ctx, name, arity) do
    if opaque?(ctx) do
      :opaque_scope
    else
      classify_resolved_unqualified(ctx, name, arity)
    end
  end

  defp classify_resolved_unqualified(ctx, name, arity) do
    info = Map.get(ctx.modules, ctx.current_module, empty_info())

    cond do
      member?(info.public_macros, name, arity) or member?(info.private_macros, name, arity) ->
        :local_macro

      member?(info.public_functions, name, arity) or member?(info.private_functions, name, arity) ->
        :local_function

      true ->
        case imported_resolution(ctx, name, arity) do
          :none ->
            cond do
              name in [:if, :unless] and kernel_imported?(ctx, name, arity) ->
                :kernel_macro

              name in [:and, :or, :&&, :||] ->
                if kernel_imported?(ctx, name, arity), do: :kernel_macro, else: :unknown_macro

              true ->
                :function
            end

          other ->
            other
        end
    end
  end

  @spec classify_remote(map(), Macro.t(), atom(), non_neg_integer()) :: atom()
  def classify_remote(ctx, target_ast, name, arity) do
    if opaque?(ctx) do
      :opaque_scope
    else
      classify_resolved_remote(ctx, target_ast, name, arity)
    end
  end

  defp classify_resolved_remote(ctx, target_ast, name, arity) do
    target = resolve_module(ctx, target_ast)

    cond do
      target == :unknown ->
        :function

      target == Kernel and name in [:if, :unless, :and, :or, :&&, :||] ->
        :kernel_macro

      Map.has_key?(ctx.modules, target) ->
        info = Map.fetch!(ctx.modules, target)

        cond do
          member?(info.public_macros, name, arity) -> :remote_macro
          true -> :function
        end

      loaded?(target) ->
        cond do
          macro_exported?(target, name, arity) -> :remote_macro
          true -> :function
        end

      MapSet.member?(ctx.requires, target) or imported_module?(ctx, target) ->
        :unknown_macro

      true ->
        :function
    end
  end

  @spec kernel_imported?(map(), atom(), non_neg_integer()) :: boolean()
  def kernel_imported?(ctx, name, arity) do
    specs = Enum.filter(ctx.imports, &(&1.module == Kernel))

    case specs do
      [] -> true
      [import | _] -> allowed?(import, name, arity, :macro)
    end
  end

  @spec index(Macro.t()) :: %{optional(module()) => module_info()}
  def index(ast) do
    {_ast, modules} = scan(ast, nil, %{})
    modules
  end

  @spec index_sources([String.t()]) :: %{optional(module()) => module_info()}
  def index_sources(sources) when is_list(sources) do
    Enum.reduce(sources, %{}, fn source, acc ->
      case Code.string_to_quoted(source, columns: true) do
        {:ok, ast} -> Map.merge(acc, index(ast))
        {:error, _} -> acc
      end
    end)
  end

  # --- Module index -----------------------------------------------------

  defp scan({:quote, _meta, _args} = node, _parent, acc), do: {node, acc}

  defp scan({:defmodule, _meta, [alias_ast, body]} = node, parent, acc) do
    name = definition_name(parent, alias_ast)

    acc =
      if is_atom(name) and not is_nil(name) do
        Map.put_new(acc, name, empty_info())
      else
        acc
      end

    {_body, acc} = scan(body, name || parent, acc)
    {node, acc}
  end

  defp scan({:defprotocol, _meta, [alias_ast, body]} = node, parent, acc) do
    name = definition_name(parent, alias_ast)

    acc =
      if is_atom(name) and not is_nil(name) do
        Map.put_new(acc, name, empty_info())
      else
        acc
      end

    {_body, acc} = scan(body, name || parent, acc)
    {node, acc}
  end

  defp scan({:defimpl, _meta, [proto_ast, opts, body]} = node, parent, acc) do
    protocol = definition_name(parent, proto_ast)

    impl_names =
      opts
      |> Keyword.get(:for, [])
      |> unwrap_impl_types()
      |> Enum.map(fn type -> definition_name(parent, type) end)

    acc =
      Enum.reduce(impl_names, acc, fn
        name, acc when is_atom(name) and not is_nil(name) -> Map.put_new(acc, name, empty_info())
        _, acc -> acc
      end)

    impl_parent =
      Enum.find(impl_names, fn name -> is_atom(name) and not is_nil(name) end) ||
        parent || protocol

    {_body, acc} = scan(body, impl_parent, acc)
    {node, acc}
  end

  defp scan({form, _meta, [head, _body]} = node, module, acc)
       when form in [:def, :defp, :defmacro, :defmacrop] and is_atom(module) do
    acc = add_definition(acc, module, form, head)
    {node, acc}
  end

  defp scan({_form, _meta, args} = node, parent, acc) when is_list(args) do
    {_args, acc} = scan_list(args, parent, acc)
    {node, acc}
  end

  defp scan({left, right} = node, parent, acc) do
    {_left, acc} = scan(left, parent, acc)
    {_right, acc} = scan(right, parent, acc)
    {node, acc}
  end

  defp scan(list, parent, acc) when is_list(list) do
    {_list, acc} = scan_list(list, parent, acc)
    {list, acc}
  end

  defp scan(node, _parent, acc), do: {node, acc}

  defp scan_list(items, parent, acc) do
    {items, acc} =
      Enum.map_reduce(items, acc, fn item, acc ->
        scan(item, parent, acc)
      end)

    {items, acc}
  end

  defp add_definition(acc, module, form, head) do
    head = unwrap_head(head)

    case head do
      {name, _meta, args} when is_atom(name) ->
        args_list = if is_list(args), do: args, else: []
        arities = definition_arities(args_list)

        info = Map.get(acc, module, empty_info())

        info =
          case form do
            form when form in [:defmacro, :defmacrop] ->
              key = if form == :defmacro, do: :public_macros, else: :private_macros

              %{
                info
                | key => Enum.reduce(arities, Map.fetch!(info, key), &MapSet.put(&2, {name, &1}))
              }

            form when form in [:def, :defp] ->
              key = if form == :def, do: :public_functions, else: :private_functions

              %{
                info
                | key => Enum.reduce(arities, Map.fetch!(info, key), &MapSet.put(&2, {name, &1}))
              }
          end

        Map.put(acc, module, info)

      _ ->
        acc
    end
  end

  defp definition_arities(args) do
    total = length(args)

    required =
      Enum.count(args, fn arg ->
        not match?({:\\, _, _}, unwrap_literal(arg))
      end)

    Enum.to_list(required..total)
  end

  defp unwrap_head({:when, _meta, [head | _guards]}), do: unwrap_head(head)

  defp unwrap_head({{:unquote, _unquote_meta, [literal]}, meta, args} = head) do
    case unwrap_literal(literal) do
      atom when is_atom(atom) and atom not in [nil, true, false] -> {atom, meta, args}
      _ -> head
    end
  end

  defp unwrap_head(head), do: head

  defp definition_name(parent, alias_ast) do
    case unwrap_block(alias_ast) do
      {:__aliases__, _meta, parts} ->
        atoms = Enum.map(parts, &unwrap_literal/1)

        if Enum.all?(atoms, &is_atom/1) do
          relative_definition(parent, atoms)
        else
          nil
        end

      {:__MODULE__, _meta, _args} ->
        parent

      atom when is_atom(atom) ->
        atom

      _ ->
        nil
    end
  end

  defp relative_definition(nil, atoms), do: concat_parts(atoms)

  defp relative_definition(parent, atoms) do
    case atoms do
      [:"Elixir" | rest] when rest != [] -> concat_parts(rest)
      _ -> Module.concat([parent | atoms])
    end
  end

  defp resolve_alias_parts(ctx, atoms) do
    case atoms do
      [] ->
        :unknown

      [:"Elixir" | rest] when rest != [] ->
        concat_parts(rest)

      [first | rest] ->
        case Map.get(ctx.aliases, first) do
          nil -> concat_parts(atoms)
          mod when rest == [] -> mod
          mod -> Module.concat([mod | rest])
        end
    end
  end

  defp concat_parts(parts) do
    case parts do
      [:"Elixir" | rest] when rest != [] -> Module.concat(rest)
      _ -> Module.concat(parts)
    end
  end

  # --- Imports and aliases ---------------------------------------------

  defp imported_resolution(ctx, name, arity) do
    Enum.find_value(ctx.imports, :none, fn import ->
      cond do
        import.module == Kernel ->
          nil

        import.module == :unknown ->
          if allowed?(import, name, arity, :macro), do: :unknown_macro, else: nil

        not allowed?(import, name, arity, :macro) and not allowed?(import, name, arity, :function) ->
          nil

        Map.has_key?(ctx.modules, import.module) ->
          info = Map.fetch!(ctx.modules, import.module)

          cond do
            member?(info.public_macros, name, arity) and allowed?(import, name, arity, :macro) ->
              :imported_macro

            member?(info.public_functions, name, arity) and
                allowed?(import, name, arity, :function) ->
              :imported_function

            true ->
              nil
          end

        loaded?(import.module) ->
          cond do
            macro_exported?(import.module, name, arity) and
                allowed?(import, name, arity, :macro) ->
              :imported_macro

            function_exported?(import.module, name, arity) and
                allowed?(import, name, arity, :function) ->
              :imported_function

            true ->
              nil
          end

        true ->
          if allowed?(import, name, arity, :macro) or allowed?(import, name, arity, :function) do
            :unknown_macro
          else
            nil
          end
      end
    end)
  end

  defp allowed?(import, name, arity, kind) do
    only_ok = filter_allows?(import.only, name, arity, kind)
    except_ok = not filter_excludes?(import.except, name, arity, kind)
    only_ok and except_ok
  end

  defp filter_allows?(nil, _name, _arity, _kind), do: true
  defp filter_allows?(:macros, _name, _arity, kind), do: kind == :macro
  defp filter_allows?(:functions, _name, _arity, kind), do: kind == :function

  defp filter_allows?(map, name, arity, _kind) when is_map(map) do
    arity in Map.get(map, name, [])
  end

  defp filter_excludes?(nil, _name, _arity, _kind), do: false
  defp filter_excludes?(:macros, _name, _arity, kind), do: kind == :macro
  defp filter_excludes?(:functions, _name, _arity, kind), do: kind == :function

  defp filter_excludes?(map, name, arity, _kind) when is_map(map) do
    arity in Map.get(map, name, [])
  end

  defp imported_module?(ctx, module) do
    Enum.any?(ctx.imports, &(&1.module == module))
  end

  defp parse_filter(nil), do: nil
  defp parse_filter(:macros), do: :macros
  defp parse_filter(:functions), do: :functions

  defp parse_filter(entries) do
    entries
    |> plain_term()
    |> List.wrap()
    |> Enum.reduce(%{}, fn
      {name, arities}, acc when is_atom(name) ->
        arities =
          arities
          |> List.wrap()
          |> Enum.filter(&is_integer/1)

        Map.put(acc, name, arities)

      _, acc ->
        acc
    end)
  end

  defp keyword_opts(args) do
    Enum.find(args, [], fn
      value when is_list(value) -> Keyword.keyword?(value)
      _ -> false
    end)
    |> plain_keyword()
  end

  defp plain_keyword(list) when is_list(list) do
    Enum.reduce(list, [], fn
      {key, value}, acc when is_atom(key) -> [{key, plain_term(value)} | acc]
      _, acc -> acc
    end)
    |> Enum.reverse()
  end

  defp plain_keyword(_), do: []

  # --- Small term helpers ----------------------------------------------

  defp alias_parts(ast) do
    case unwrap_block(ast) do
      {:__aliases__, _meta, parts} -> Enum.map(parts, &unwrap_literal/1)
      other -> [unwrap_literal(other)]
    end
  end

  defp unwrap_block({:__block__, _meta, [inner]}), do: unwrap_block(inner)
  defp unwrap_block(other), do: other

  defp unwrap_literal({:__hering_literal__, _meta, [value]}), do: unwrap_literal(value)
  defp unwrap_literal(other), do: other

  defp plain_term({:__hering_literal__, _meta, [value]}), do: plain_term(value)

  defp plain_term(list) when is_list(list) do
    Enum.map(list, &plain_term/1)
  end

  defp plain_term({key, value}) do
    {plain_term(key), plain_term(value)}
  end

  defp plain_term({form, meta, args}) when is_list(meta) and is_list(args) do
    {plain_term(form), meta, Enum.map(args, &plain_term/1)}
  end

  defp plain_term(other), do: other

  defp unwrap_impl_types({:__hering_literal__, _meta, [payload]}),
    do: unwrap_impl_types(payload)

  defp unwrap_impl_types({:__block__, _meta, [inner]}), do: unwrap_impl_types(inner)
  defp unwrap_impl_types(list) when is_list(list), do: list
  defp unwrap_impl_types(single), do: [single]

  defp empty_info do
    %{
      public_macros: MapSet.new(),
      private_macros: MapSet.new(),
      public_functions: MapSet.new(),
      private_functions: MapSet.new()
    }
  end

  defp member?(set, name, arity), do: MapSet.member?(set, {name, arity})

  defp loaded?(module) when is_atom(module) do
    Code.ensure_loaded?(module)
  rescue
    _ -> false
  end
end
