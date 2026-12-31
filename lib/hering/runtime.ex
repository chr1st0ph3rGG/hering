defmodule Hering.Runtime do
  @moduledoc """
  Per-run hit counters for Hering sites.

  `start/2` reserves an opaque run token atomically in the OTP-owned
  `Hering.Runtime.Registry` and creates an isolated counter table owned by
  that registry. Counters are updated atomically, so concurrent processes can
  record hits on the same run without losing increments. Runs never share
  counters.

  Lifecycle:

    * `hit/2` is the strict public API: unknown IDs, closed runs and invalid
      run handles raise `ArgumentError`.
    * `record/2` is the internal injected-code API: it returns `:ok` and never
      raises solely because a run has closed, the token is unknown or its
      registry disappeared. If an active run encounters an unexpected counter
      error (for example an unknown site ID), the run is marked incomplete and
      `close/1` reports `{:error, {:incomplete, reason}}` instead of silently
      dropping the error.
    * `snapshot/1` returns current counts for an active, non-invalidated run and
      raises for stopped, closed or invalidated runs.
    * `close/1` is the finalization operation: after callers have joined all
      known writers it atomically returns `{:ok, counts}` once and removes the
      run and its token reservation. Repeated or stale closes return
      `{:error, :closed}` without affecting a newer run that reuses the token.
    * `stop/1` is idempotent cleanup; it only releases the exact counter table
      generation in the handle and never removes a replacement run.
  """

  alias Hering.Runtime.Registry

  @registry_table :hering_runtime_registry
  @invalid_marker :"$hering_invalid"
  @writer_count_key :"$hering_writers_active"
  @closing_key :"$hering_closing"
  @writer_key :"$hering_writer"
  @tracked_writer_key {__MODULE__, :tracked_writer}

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
  IDs raise `ArgumentError`. Explicit tokens are reserved atomically; a
  duplicate active token raises `ArgumentError`.
  """
  @spec start([String.t()], keyword()) :: {:ok, t()}
  def start(site_ids, opts \\ []) when is_list(site_ids) and is_list(opts) do
    validate_ids!(site_ids)
    token = validate_token!(Keyword.get(opts, :token) || new_token())

    case reserve_token(token, site_ids, 2) do
      {:ok, table} ->
        {:ok, %__MODULE__{token: token, table: table}}

      {:error, :duplicate_token} ->
        raise ArgumentError, "duplicate runtime token"

      {:error, reason} ->
        raise ArgumentError,
              "could not start Hering runtime registry: #{inspect(reason)}"
    end
  end

  @doc """
  Records one hit for `id` through the strict public API.

  Accepts a run handle or its embedded token. Unknown IDs, stopped/closed runs,
  invalidated runs and invalid IDs raise `ArgumentError`.
  """
  @spec hit(t() | String.t(), String.t()) :: :ok
  def hit(run_or_token, id)

  def hit(%__MODULE__{token: token, table: table}, id) do
    ensure_handle_active!(token, table)
    admitted_hit!(table, id)
  end

  def hit(token, id) when is_binary(token) do
    case lookup_table(token) do
      {:ok, table} ->
        ensure_table_not_invalidated!(table)
        admitted_hit!(table, id)

      :error ->
        raise ArgumentError, "unknown or stopped Hering runtime token"
    end
  end

  def hit(_token, id) do
    raise ArgumentError, "invalid site id: #{inspect(id)}"
  end

  @doc """
  Internal injected-code hit recorder that is closed-run tolerant.

  Returns `:ok` without raising when `token` is unknown, the run has been
  closed/stopped or the registry disappeared. An unexpected counter error on
  an active run marks that run's evidence incomplete for `close/1`.
  """
  @spec record(String.t(), String.t()) :: :ok
  def record(token, id) when is_binary(token) and is_binary(id) do
    case lookup_table(token) do
      {:ok, table} -> record_on_table(table, id)
      :error -> :ok
    end
  end

  def record(_token, _id), do: :ok

  @doc """
  Returns the current hit counts as a map of site ID to non-negative integer.
  """
  @spec snapshot(t()) :: %{String.t() => non_neg_integer()}
  def snapshot(%__MODULE__{token: token, table: table}) do
    case lookup_table(token) do
      {:ok, ^table} ->
        ensure_table_not_invalidated!(table)

        counts =
          try do
            :ets.tab2list(table)
          rescue
            ArgumentError ->
              # Translate ETS lifecycle failures to the documented Hering runtime error.
              # credo:disable-for-next-line Credo.Check.Warning.RaiseInsideRescue
              raise ArgumentError, "Hering runtime is stopped or closed"
          end

        for {id, hits} <- counts, is_binary(id), into: %{}, do: {id, hits}

      _missing_or_replaced ->
        raise ArgumentError, "Hering runtime is stopped or closed"
    end
  end

  @doc """
  Finalizes a run and returns its exact joined counts once.

  After all known writers have joined, `{:ok, counts}` includes every admitted
  hit. Concurrent or repeated finalization returns `{:error, :closed}` for
  losers. If an unexpected counter error was recorded, returns
  `{:error, {:incomplete, reason}}`. Still-alive known writer processes make
  the strict close fail closed with `{:error, {:incomplete, {:active_writers,
  pids}}}`; report paths that need to retain the counts use `finalize/1` and
  record the missing quiescence as incomplete evidence.
  """
  @spec close(t()) :: {:ok, map()} | {:error, term()}
  def close(%__MODULE__{token: token, table: table}) do
    Registry.close(token, table)
  end

  @doc """
  One-time evidence finalization that returns finalized counts together with
  quiescence metadata (`%{active_writers: [pid]}`).

  The returned counts include every hit admitted before the finalization
  boundary. Alive known writer processes reported in `active_writers` may
  still attempt late writes; those are ignored (never raise in user code) and
  callers must not claim complete evidence for the affected run.
  """
  @spec finalize(t()) :: {:ok, map(), %{active_writers: [pid()]}} | {:error, term()}
  def finalize(%__MODULE__{token: token, table: table}) do
    case Registry.finalize(token, table) do
      {:ok, counts, active_writers} ->
        {:ok, counts, %{active_writers: active_writers}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Stops a run and frees its counters. Calling `stop/1` repeatedly is safe and
  returns `:ok`; a stale handle never removes a newer run with the same token.
  """
  @spec stop(t()) :: :ok
  def stop(%__MODULE__{token: token, table: table}) do
    Registry.release(token, table)
  end

  defp reserve_token(token, site_ids, attempts) do
    case Registry.reserve(token, site_ids) do
      {:ok, table} ->
        {:ok, table}

      {:error, {:registry_unavailable, _reason}} when attempts > 1 ->
        reserve_token(token, site_ids, attempts - 1)

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp admitted_hit!(table, id) do
    case admit_writer(table) do
      :ok ->
        try do
          track_writer(table)
          do_hit(table, id)
        after
          release_writer(table)
        end

      :rejected ->
        raise ArgumentError, "Hering runtime is stopped or closed"
    end
  end

  defp admit_writer(table) do
    try do
      :ets.update_counter(table, @writer_count_key, {2, 1}, {@writer_count_key, 0})

      case :ets.lookup(table, @closing_key) do
        [] ->
          :ok

        _closing ->
          release_writer(table)
          :rejected
      end
    rescue
      ArgumentError -> :rejected
    end
  end

  defp release_writer(table) do
    :ets.update_counter(table, @writer_count_key, {2, -1})
    :ok
  rescue
    ArgumentError -> :ok
  end

  defp track_writer(table) do
    # Bounded per-process cache: one entry holding the most recent run table,
    # not one entry per unique run (long-lived writers across many runs).
    if Process.get(@tracked_writer_key) != table do
      try do
        :ets.insert_new(table, {{@writer_key, self()}, true})
        Process.put(@tracked_writer_key, table)
      rescue
        ArgumentError -> :ok
      end
    end

    :ok
  end

  defp do_hit(table, id) when is_binary(id) do
    try do
      :ets.update_counter(table, id, {2, 1})
      :ok
    rescue
      ArgumentError ->
        if :ets.info(table) == :undefined do
          # Deliberately distinguish a closed table from an unknown site.
          # credo:disable-for-next-line Credo.Check.Warning.RaiseInsideRescue
          raise ArgumentError, "Hering runtime is stopped or closed"
        else
          # Translate the ETS error to the public unknown-site error.
          # credo:disable-for-next-line Credo.Check.Warning.RaiseInsideRescue
          raise ArgumentError, "unknown site id: #{inspect(id)}"
        end
    end
  end

  defp do_hit(_table, id) do
    raise ArgumentError, "invalid site id: #{inspect(id)}"
  end

  defp record_on_table(table, id) do
    case admit_writer(table) do
      :ok ->
        try do
          track_writer(table)

          try do
            :ets.update_counter(table, id, {2, 1})
            :ok
          rescue
            ArgumentError -> mark_table_invalid(table, :unexpected_counter_error)
          end
        after
          release_writer(table)
        end

      :rejected ->
        :ok
    end
  end

  defp mark_table_invalid(table, reason) do
    try do
      :ets.insert_new(table, {@invalid_marker, reason})
      :ok
    rescue
      ArgumentError -> :ok
    end
  end

  defp ensure_handle_active!(token, table) do
    case lookup_table(token) do
      {:ok, ^table} -> ensure_table_not_invalidated!(table)
      _missing_or_replaced -> raise ArgumentError, "Hering runtime is stopped or closed"
    end
  end

  defp ensure_table_not_invalidated!(table) do
    marker = @invalid_marker

    case :ets.lookup(table, marker) do
      [{^marker, reason}] ->
        raise ArgumentError, "Hering runtime is invalidated: #{inspect(reason)}"

      [] ->
        :ok
    end
  rescue
    ArgumentError ->
      # Present the stable lifecycle error instead of leaking ETS internals.
      # credo:disable-for-next-line Credo.Check.Warning.RaiseInsideRescue
      raise ArgumentError, "Hering runtime is stopped, closed or invalidated"
  end

  defp lookup_table(token) do
    case :ets.lookup(@registry_table, token) do
      [{^token, table}] -> {:ok, table}
      [] -> :error
    end
  rescue
    ArgumentError -> :error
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
end
