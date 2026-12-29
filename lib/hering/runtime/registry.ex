defmodule Hering.Runtime.Registry do
  @moduledoc """
  OTP-managed owner for Hering run counters and token reservations.

  A single unnamed-by-caller GenServer is registered under this module name.
  It owns the named registry ETS table and every active run's counter table,
  so counter tables do not vanish when the process that called
  `Hering.Runtime.start/2` exits. Reservations, releases and finalization are
  serialized inside this process; a token can only be reserved once and a
  release only deletes the exact counter table generation it was given.

  The registry is started on demand and is intentionally not linked to its
  first caller. If it terminates, its owned ETS tables disappear with it:
  old handles fail visibly and the next `start/2` creates a fresh empty
  registry.
  """

  use GenServer

  @registry_table :hering_runtime_registry
  @invalid_marker :"$hering_invalid"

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
    if Process.whereis(__MODULE__) == nil do
      {:error, :registry_unavailable}
    else
      try do
        GenServer.call(__MODULE__, {:close, token, table}, 5_000)
      catch
        :exit, _reason -> {:error, :registry_unavailable}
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

    {:ok, %{registry: table}}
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
        :ets.delete(@registry_table, token)
        safe_delete_table(table)

      _other_generation_or_missing ->
        :ok
    end

    {:reply, :ok, state}
  end

  def handle_call({:close, token, table}, _from, state) do
    reply =
      case :ets.lookup(@registry_table, token) do
        [{^token, ^table}] ->
          result = finalize_table(table)
          :ets.delete(@registry_table, token)
          safe_delete_table(table)
          result

        _other_generation_or_missing ->
          {:error, :closed}
      end

    {:reply, reply, state}
  end

  def handle_call(message, _from, state) do
    {:reply, {:error, {:unknown_registry_call, message}}, state}
  end

  defp finalize_table(table) do
    case :ets.lookup(table, @invalid_marker) do
      [{@invalid_marker, reason}] ->
        {:error, {:incomplete, reason}}

      [] ->
        counts =
          for {id, hits} <- :ets.tab2list(table), is_binary(id), into: %{} do
            {id, hits}
          end

        {:ok, counts}
    end
  rescue
    ArgumentError -> {:error, :closed}
  end

  defp safe_delete_table(table) do
    :ets.delete(table)
    :ok
  rescue
    ArgumentError -> :ok
  end
end
