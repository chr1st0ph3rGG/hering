defmodule Hering.Runtime do
  @moduledoc """
  Per-run hit counters for Hering sites.

  `start/1` creates an isolated ETS table holding one counter per inventory
  site ID. Counters are updated atomically, so concurrent processes can call
  `hit/2` on the same run without losing increments. Runs never share
  counters; the only global state is a small registry mapping opaque run
  tokens to their tables, which lets instrumented code address its run with a
  literal token embedded at compile time.
  """

  @registry :hering_runtime_registry

  @enforce_keys [:token, :table]
  defstruct [:token, :table]

  @type t :: %__MODULE__{token: String.t(), table: :ets.tid()}

  @doc """
  Generates an opaque run token suitable for embedding in instrumented code.
  """
  @spec new_token() :: String.t()
  def new_token do
    "hr_" <>
      Integer.to_string(System.unique_integer([:positive, :monotonic])) <>
      "_" <> Base.url_encode64(:crypto.strong_rand_bytes(9), padding: false)
  end

  @doc """
  Starts a new isolated run for the given site IDs.

  The inventory contains every ID with a zero counter. Duplicate or invalid
  IDs raise `ArgumentError`.

  The optional `:token` is used by the instrumenter, which embeds the token in
  the compiled code before the run exists. Tokens must be non-empty binaries
  and must not collide with an active run.
  """
  @spec start([String.t()], keyword()) :: {:ok, t()}
  def start(site_ids, opts \\ []) when is_list(site_ids) and is_list(opts) do
    ensure_registry()
    cleanup_stale_registry_entries()
    validate_ids!(site_ids)
    token = validate_token!(Keyword.get(opts, :token) || new_token())

    if :ets.member(@registry, token) do
      raise ArgumentError, "duplicate runtime token"
    end

    table =
      :ets.new(:hering_hits, [
        :set,
        :public,
        write_concurrency: true,
        read_concurrency: true
      ])

    true = :ets.insert(table, Enum.map(site_ids, &{&1, 0}))
    true = :ets.insert(@registry, {token, table})

    {:ok, %__MODULE__{token: token, table: table}}
  end

  @doc """
  Records one hit for `id` in `run`.

  Accepts a run handle or its embedded token. Unknown IDs and stopped runs
  raise `ArgumentError`.
  """
  @spec hit(t() | String.t(), String.t()) :: :ok
  def hit(run_or_token, id)

  def hit(%__MODULE__{table: table}, id), do: do_hit(table, id)

  def hit(token, id) when is_binary(token) do
    case lookup_token(token) do
      {:ok, table} -> do_hit(table, id)
      :error -> raise ArgumentError, "unknown or stopped Hering runtime token"
    end
  end

  @doc """
  Returns the current hit counts as a map of site ID to non-negative integer.
  """
  @spec snapshot(t()) :: %{String.t() => non_neg_integer()}
  def snapshot(%__MODULE__{table: table}) do
    ensure_active!(table)
    table |> :ets.tab2list() |> Map.new()
  end

  @doc """
  Stops a run and frees its counters. Calling `stop/1` repeatedly is safe and
  returns `:ok`.
  """
  @spec stop(t()) :: :ok
  def stop(%__MODULE__{token: token, table: table}) do
    if :ets.whereis(@registry) != :undefined do
      :ets.delete(@registry, token)
    end

    try do
      :ets.delete(table)
    rescue
      ArgumentError -> :ok
    end

    :ok
  end

  defp do_hit(table, id) when is_binary(id) do
    ensure_active!(table)

    try do
      :ets.update_counter(table, id, {2, 1})
      :ok
    rescue
      ArgumentError -> raise ArgumentError, "unknown site id: #{inspect(id)}"
    end
  end

  defp do_hit(_table, id) do
    raise ArgumentError, "invalid site id: #{inspect(id)}"
  end

  defp ensure_active!(table) do
    if :ets.info(table) == :undefined do
      raise ArgumentError, "Hering runtime is stopped"
    end
  end

  defp lookup_token(token) do
    if :ets.whereis(@registry) == :undefined do
      :error
    else
      case :ets.lookup(@registry, token) do
        [{^token, table}] -> {:ok, table}
        [] -> :error
      end
    end
  end

  defp validate_token!(token) when is_binary(token) and token != "", do: token

  defp validate_token!(token) do
    raise ArgumentError, "invalid runtime token: #{inspect(token)}"
  end

  defp validate_ids!(ids) do
    Enum.each(ids, fn id ->
      unless is_binary(id) and id != "" do
        raise ArgumentError, "invalid site id: #{inspect(id)}"
      end
    end)

    if length(Enum.uniq(ids)) != length(ids) do
      raise ArgumentError, "duplicate site id in runtime inventory"
    end
  end

  defp ensure_registry do
    case :ets.whereis(@registry) do
      :undefined ->
        # The registry table must outlive the process that happens to start
        # the first run, so a dedicated unlinked owner process holds it.
        spawn(fn ->
          try do
            :ets.new(@registry, [:named_table, :set, :public, read_concurrency: true])
            Process.sleep(:infinity)
          rescue
            ArgumentError -> :ok
          end
        end)

        wait_for_registry(1_000)

      tid ->
        tid
    end
  end

  defp wait_for_registry(0) do
    raise ArgumentError, "could not create Hering runtime registry"
  end

  defp wait_for_registry(attempts) do
    case :ets.whereis(@registry) do
      :undefined ->
        Process.sleep(1)
        wait_for_registry(attempts - 1)

      tid ->
        tid
    end
  end

  defp cleanup_stale_registry_entries do
    for {token, table} <- :ets.tab2list(@registry), :ets.info(table) == :undefined do
      :ets.delete(@registry, token)
    end

    :ok
  end
end
