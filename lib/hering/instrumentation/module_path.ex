defmodule Hering.Instrumentation.ModulePath do
  @moduledoc """
  Internal shared resolver for annotated source module paths and definitions.

  Both `Hering.Instrumentation.Context` (lexical scope/index) and
  `Hering.Instrumenter` (report module list) use this module so relative
  modules, absolute `Elixir.` aliases, `__MODULE__` segments, and annotated
  literal/block wrappers resolve through one implementation. Not a public API.
  """

  @type alias_parts :: [atom() | :__MODULE__]

  @doc false
  @spec unwrap_block(Macro.t()) :: Macro.t()
  def unwrap_block({:__block__, _meta, [inner]}), do: unwrap_block(inner)
  def unwrap_block(other), do: other

  @doc false
  @spec unwrap_literal(Macro.t()) :: Macro.t()
  def unwrap_literal({:__hering_literal__, _meta, [value]}), do: unwrap_literal(value)
  def unwrap_literal(other), do: other

  @doc false
  @spec unwrap_impl_types(Macro.t()) :: [Macro.t()]
  def unwrap_impl_types({:__hering_literal__, _meta, [payload]}),
    do: unwrap_impl_types(payload)

  def unwrap_impl_types({:__block__, _meta, [inner]}), do: unwrap_impl_types(inner)
  def unwrap_impl_types(list) when is_list(list), do: list
  def unwrap_impl_types(single), do: [single]

  @doc false
  @spec impl_types(keyword()) :: [Macro.t()]
  def impl_types(opts) when is_list(opts) do
    opts
    |> Keyword.get(:for, [])
    |> unwrap_impl_types()
  end

  @doc false
  @spec impl_modules(module() | nil, Macro.t(), keyword()) :: [module()]
  def impl_modules(parent, proto_ast, opts) when is_list(opts) do
    protocol = definition(parent, proto_ast)

    opts
    |> impl_types()
    |> Enum.map(fn type_ast ->
      type = definition(parent, type_ast)

      if valid_module?(protocol) and valid_module?(type) do
        Module.concat([protocol, type])
      else
        nil
      end
    end)
    |> Enum.reject(&is_nil/1)
  end

  @doc false
  @spec definition(module() | nil, Macro.t()) :: module() | nil
  def definition(parent, ast) do
    case unwrap_literal(unwrap_block(ast)) do
      {:__aliases__, _meta, parts} ->
        case alias_parts(parts) do
          {:ok, [:__MODULE__ | rest]} -> relative_marker_definition(parent, rest)
          {:ok, atoms} -> relative_definition(parent, atoms)
          :error -> nil
        end

      {:__MODULE__, _meta, _args} ->
        parent

      atom when is_atom(atom) and atom not in [nil, true, false] ->
        atom

      _other ->
        nil
    end
  end

  @doc false
  @spec resolve(Macro.t(), module() | nil, map()) :: module() | :unknown
  def resolve(ast, current_module, aliases) when is_map(aliases) do
    case unwrap_block(ast) do
      {:__aliases__, _meta, parts} ->
        case resolve_alias_atoms(parts, current_module) do
          {:ok, atoms} -> resolve_alias_parts(aliases, atoms)
          :error -> :unknown
        end

      {:__MODULE__, _meta, _args} ->
        current_module || :unknown

      atom when is_atom(atom) ->
        if atom in [nil, true, false], do: :unknown, else: atom

      _other ->
        :unknown
    end
  end

  @doc false
  @spec module_names(Macro.t()) :: [module()]
  def module_names(ast) do
    ast
    |> collect_modules([], nil)
    |> Enum.reverse()
  end

  defp collect_modules({:defmodule, _meta, [alias_ast, body]}, acc, parent) do
    name = definition(parent, alias_ast)
    acc = if is_atom(name) and not is_nil(name), do: [name | acc], else: acc
    collect_modules(body, acc, next_parent(name, parent))
  end

  defp collect_modules({:defprotocol, _meta, [alias_ast, body]}, acc, parent) do
    name = definition(parent, alias_ast)
    acc = if is_atom(name) and not is_nil(name), do: [name | acc], else: acc
    collect_modules(body, acc, next_parent(name, parent))
  end

  defp collect_modules({:quote, _meta, _args}, acc, _parent), do: acc

  defp collect_modules({:defimpl, _meta, [proto_ast, opts, body]}, acc, parent) do
    protocol = definition(parent, proto_ast)
    impl_modules = impl_modules(parent, proto_ast, opts)
    acc = Enum.reduce(impl_modules, acc, fn name, acc -> [name | acc] end)
    collect_modules(body, acc, List.first(impl_modules) || parent || protocol)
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

  defp next_parent(name, _parent) when is_atom(name) and not is_nil(name), do: name
  defp next_parent(_name, parent), do: parent

  defp valid_module?(module), do: is_atom(module) and not is_nil(module)

  defp alias_parts(parts) when is_list(parts) do
    Enum.reduce_while(parts, {:ok, []}, fn part, {:ok, acc} ->
      case normalize_alias_part(part) do
        {:ok, value} -> {:cont, {:ok, [value | acc]}}
        :error -> {:halt, :error}
      end
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      :error -> :error
    end
  end

  defp normalize_alias_part(part) do
    case unwrap_literal(unwrap_block(part)) do
      {:__MODULE__, _meta, _args} ->
        {:ok, :__MODULE__}

      atom when is_atom(atom) and atom not in [nil, true, false] ->
        {:ok, atom}

      _other ->
        :error
    end
  end

  defp resolve_alias_atoms(parts, current_module) do
    case alias_parts(parts) do
      {:ok, [:__MODULE__ | rest]} ->
        if valid_module?(current_module) and :__MODULE__ not in rest do
          {:ok, module_parts(current_module) ++ rest}
        else
          :error
        end

      {:ok, atoms} ->
        if :__MODULE__ in atoms, do: :error, else: {:ok, atoms}

      :error ->
        :error
    end
  end

  defp relative_marker_definition(parent, []) when is_atom(parent) and not is_nil(parent),
    do: parent

  defp relative_marker_definition(parent, rest) do
    if valid_module?(parent) and :__MODULE__ not in rest do
      Module.concat([parent | rest])
    else
      nil
    end
  end

  defp relative_definition(_parent, atoms) when atoms == [], do: nil

  defp relative_definition(parent, atoms) do
    if :__MODULE__ in atoms do
      nil
    else
      case atoms do
        [:"Elixir" | rest] when rest != [] ->
          concat_parts(rest)

        _other ->
          if is_nil(parent), do: concat_parts(atoms), else: Module.concat([parent | atoms])
      end
    end
  end

  defp resolve_alias_parts(_aliases, []), do: :unknown

  defp resolve_alias_parts(_aliases, [:"Elixir" | rest]) when rest != [] do
    concat_parts(rest)
  end

  defp resolve_alias_parts(aliases, [first | rest]) do
    case Map.get(aliases, first) do
      nil -> concat_parts([first | rest])
      mod when rest == [] -> mod
      mod -> Module.concat([mod | rest])
    end
  end

  defp concat_parts([]), do: nil

  defp concat_parts([:"Elixir" | rest]) when rest != [] do
    Module.concat(rest)
  end

  defp concat_parts(parts), do: Module.concat(parts)

  defp module_parts(module) do
    module
    |> Module.split()
    |> Enum.map(&String.to_atom/1)
  end
end
