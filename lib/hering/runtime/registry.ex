defmodule Hering.Runtime.Registry do
  @moduledoc """
  OTP-managed owner for Hering run counters and token reservations.

  A single unnamed-by-caller GenServer is registered under this module name.
  It owns the named registry ETS table and every active run's counter table,
  so counter tables do not vanish when the process that called
  `Hering.Runtime.start/2` exits. Reservations, releases and finalization
  claim/finish transitions are serialized inside this process; a token can
  only be reserved once and a release only deletes the exact counter table
  generation it was given. Waiting for in-flight writers and collecting
  counts happen in the claiming caller process after the closing marker is
  set, so an unrelated start/release is not blocked by a slow or stuck
  finalization; the GenServer monitors the claimant and cleans up if it dies
  before finishing.

  The registry is started on demand and is intentionally not linked to its
  first caller. If it terminates, its owned ETS tables disappear with it:
  old handles fail visibly and the next `start/2` creates a fresh empty
  registry.
  """

  use GenServer

  @registry_table :hering_runtime_registry
  @invalid_marker :"$hering_invalid"
  @writer_count_key :"$hering_writers_active"
  @closing_key :"$hering_closing"
  @writer_key :"$hering_writer"

  @type table :: :ets.tid()

  @spec ensure_started() :: {:ok, pid()} | {:error, term()}
  def ensure_started do
    case Process.whereis(__MODULE__) do
      nil ->
        case GenServer.start(__MODULE__, :ok, name: __MODULE__) do
          {:ok, pid} -> {:ok, pid}
          {:error, {:already_started, pid}} -> {:ok, pid}
          {:error, reason} -> {:error, reason}
        end

      pid ->
        {:ok, pid}
    end
  end

  @spec reserve(String.t(), [String.t()]) :: {:ok, table()} | {:error, term()}
  def reserve(token, site_ids) when is_binary(token) and is_list(site_ids) do
    with {:ok, _pid} <- ensure_started() do
      call_registry({:reserve, token, site_ids})
    end
  end

  @spec lookup(String.t()) :: {:ok, table()} | :error
  def lookup(token) when is_binary(token) do
    case :ets.lookup(@registry_table, token) do
      [{^token, table}] -> {:ok, table}
      [] -> :error
    end
  rescue
    ArgumentError -> :error
  end

  @spec release(String.t(), table()) :: :ok
  def release(token, table) do
    if Process.whereis(__MODULE__) == nil do
      :ok
    else
      try do
        GenServer.call(__MODULE__, {:release, token, table}, 5_000)
      catch
        :exit, _reason -> :ok
      end
    end
  end

  @spec close(String.t(), table()) :: {:ok, map()} | {:error, term()}
  def close(token, table) do
    case finalize(token, table) do
      {:ok, counts, []} ->
        {:ok, counts}

      {:ok, _counts, active_writers} ->
        {:error, {:incomplete, {:active_writers, active_writers}}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @spec finalize(String.t(), table()) :: {:ok, map(), [pid()]} | {:error, term()}
  def finalize(token, table) do
    if Process.whereis(__MODULE__) == nil do
      {:error, :registry_unavailable}
    else
      case call_registry({:claim_finalize, token, table}) do
        {:ok, :claimed} ->
          result = finalize_claimed_table(table, self())

          case call_registry({:finish_finalize, token, table}) do
            :ok -> result
            {:error, reason} -> {:error, reason}
          end

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  @spec invalid_marker() :: atom()
  def invalid_marker, do: @invalid_marker

  defp call_registry(message) do
    try do
      GenServer.call(__MODULE__, message, 5_000)
    catch
      :exit, reason -> {:error, {:registry_unavailable, reason}}
    end
  end

  @impl true
  def init(:ok) do
    table =
      :ets.new(@registry_table, [
        :named_table,
        :set,
        :public,
        read_concurrency: true
      ])

    {:ok, %{registry: table, pending: %{}}}
  end

  @impl true
  def handle_call({:reserve, token, site_ids}, _from, state) do
    if :ets.member(@registry_table, token) do
      {:reply, {:error, :duplicate_token}, state}
    else
      table =
        :ets.new(:hering_hits, [
          :set,
          :public,
          write_concurrency: true,
          read_concurrency: true
        ])

      true = :ets.insert(table, Enum.map(site_ids, &{&1, 0}))
      true = :ets.insert(@registry_table, {token, table})
      {:reply, {:ok, table}, state}
    end
  end

  def handle_call({:release, token, table}, _from, state) do
    case :ets.lookup(@registry_table, token) do
      [{^token, ^table}] ->
        unless table_closing?(table) do
          delete_registered_table(token, table)
        end

      _other_generation_or_missing ->
        :ok
    end

    {:reply, :ok, state}
  end

  def handle_call({:claim_finalize, token, table}, {caller, _tag}, state) do
    case :ets.lookup(@registry_table, token) do
      [{^token, ^table}] ->
        if table_closing?(table) do
          {:reply, {:error, :closed}, state}
        else
          true = :ets.insert(table, {@closing_key, true})
          ref = Process.monitor(caller)

          pending =
            Map.put(state.pending, {token, table}, %{ref: ref, caller: caller})

          {:reply, {:ok, :claimed}, %{state | pending: pending}}
        end

      _other_generation_or_missing ->
        {:reply, {:error, :closed}, state}
    end
  end

  def handle_call({:finish_finalize, token, table}, _from, state) do
    case Map.pop(state.pending, {token, table}) do
      {nil, _pending} ->
        {:reply, {:error, :closed}, state}

      {%{ref: ref}, pending} ->
        Process.demonitor(ref, [:flush])
        delete_registered_table(token, table)
        {:reply, :ok, %{state | pending: pending}}
    end
  end

  def handle_call(message, _from, state) do
    {:reply, {:error, {:unknown_registry_call, message}}, state}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    pending_entry =
      Enum.find(state.pending, fn {_key, info} ->
        info.ref == ref
      end)

    case pending_entry do
      nil ->
        {:noreply, state}

      {{token, table}, _info} ->
        delete_registered_table(token, table)
        {:noreply, %{state | pending: Map.delete(state.pending, {token, table})}}
    end
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp table_closing?(table) do
    case :ets.lookup(table, @closing_key) do
      [{@closing_key, true}] -> true
      _other -> false
    end
  rescue
    ArgumentError -> true
  end

  defp delete_registered_table(token, table) do
    case :ets.lookup(@registry_table, token) do
      [{^token, ^table}] ->
        :ets.delete(@registry_table, token)
        safe_delete_table(table)

      _other_generation_or_missing ->
        :ok
    end
  rescue
    ArgumentError -> :ok
  end

  defp finalize_claimed_table(table, caller) do
    with :ok <- wait_for_inflight_writers(table),
         :ok <- ensure_not_invalidated(table) do
      counts =
        for {id, hits} <- :ets.tab2list(table), is_binary(id), into: %{} do
          {id, hits}
        end

      {:ok, counts, active_writer_pids(table, caller)}
    end
  rescue
    ArgumentError -> {:error, :closed}
  end

  defp wait_for_inflight_writers(table, attempts \\ 100_000) do
    in_flight =
      case :ets.lookup(table, @writer_count_key) do
        [{@writer_count_key, count}] when is_integer(count) and count > 0 -> count
        _ -> 0
      end

    cond do
      in_flight == 0 ->
        :ok

      attempts <= 0 ->
        {:error, {:incomplete, {:writers_not_quiesced, in_flight}}}

      true ->
        :erlang.yield()
        wait_for_inflight_writers(table, attempts - 1)
    end
  end

  defp ensure_not_invalidated(table) do
    case :ets.lookup(table, @invalid_marker) do
      [{@invalid_marker, reason}] -> {:error, {:incomplete, reason}}
      [] -> :ok
    end
  end

  defp active_writer_pids(table, caller) do
    registry_pid = Process.whereis(__MODULE__)

    table
    |> :ets.match({{@writer_key, :"$1"}, :_})
    |> List.flatten()
    |> Enum.filter(fn pid ->
      is_pid(pid) and pid != caller and pid != registry_pid and Process.alive?(pid)
    end)
    |> Enum.sort()
  end

  defp safe_delete_table(table) do
    :ets.delete(table)
    :ok
  rescue
    ArgumentError -> :ok
  end
end
