defmodule Hering.Execution.PublicationLock do
  @moduledoc """
  Cross-process exclusive ownership of the default report publication target.

  The lock is a directory under `cover/` whose owner metadata is written in a
  temporary directory and atomically renamed into place. Ownership covers stale
  report removal, staging, worker execution, report validation, promotion and
  cleanup. A second controller targeting the same project fails explicitly
  while the owner is alive; a lock left behind by a dead controller (same-host
  PID plus `/proc` start time and boot id check) is reclaimed atomically before
  a new run starts.
  """

  @lock_dir_name ".hering-publish.lock"
  @owner_file "owner.json"
  @boot_id_path "/proc/sys/kernel/random/boot_id"
  @max_attempts 20

  @type t :: %__MODULE__{root: String.t(), run_id: String.t(), lock_dir: String.t()}
  defstruct [:root, :run_id, :lock_dir]

  @spec lock_path(String.t()) :: String.t()
  def lock_path(root) when is_binary(root) do
    Path.join([root, "cover", @lock_dir_name])
  end

  @spec acquire(String.t(), String.t()) ::
          {:ok, t()} | {:error, {:publish_busy, map()}} | {:error, term()}
  def acquire(root, run_id) when is_binary(root) and is_binary(run_id) do
    cover_dir = Path.join(root, "cover")
    lock_dir = lock_path(root)

    try do
      File.mkdir_p!(cover_dir)
      do_acquire(root, cover_dir, lock_dir, run_id, @max_attempts)
    rescue
      exception -> {:error, {:lock_failed, Exception.message(exception)}}
    end
  end

  @spec release(t()) :: :ok
  def release(%__MODULE__{run_id: run_id, lock_dir: lock_dir}) do
    case read_owner(lock_dir) do
      %{"run_id" => ^run_id} ->
        trash = "#{lock_dir}.release.#{run_id}.#{System.unique_integer([:positive])}"

        case File.rename(lock_dir, trash) do
          :ok -> File.rm_rf(trash)
          _ -> :ok
        end

      _other ->
        :ok
    end

    :ok
  end

  @spec owner(String.t()) :: map() | nil
  def owner(root) when is_binary(root) do
    root |> lock_path() |> read_owner()
  end

  defp do_acquire(_root, _cover_dir, _lock_dir, _run_id, attempts) when attempts <= 0 do
    {:error, {:publish_busy, %{"reason" => "lock acquisition attempts exhausted"}}}
  end

  defp do_acquire(root, cover_dir, lock_dir, run_id, attempts) do
    tmp_dir =
      Path.join(
        cover_dir,
        ".hering-publish.tmp.#{run_id}.#{System.unique_integer([:positive])}"
      )

    metadata = owner_metadata(run_id)

    try do
      File.mkdir_p!(tmp_dir)
      File.write!(Path.join(tmp_dir, @owner_file), JSON.encode!(metadata) <> "\n")

      case File.rename(tmp_dir, lock_dir) do
        :ok ->
          {:ok, %__MODULE__{root: root, run_id: run_id, lock_dir: lock_dir}}

        {:error, _reason} ->
          File.rm_rf(tmp_dir)
          handle_existing_lock(root, cover_dir, lock_dir, run_id, attempts)
      end
    rescue
      exception ->
        File.rm_rf(tmp_dir)
        {:error, {:lock_failed, Exception.message(exception)}}
    end
  end

  defp handle_existing_lock(root, cover_dir, lock_dir, run_id, attempts) do
    if File.dir?(lock_dir) do
      owner = read_owner(lock_dir)

      if owner && owner_alive?(owner) do
        {:error, {:publish_busy, owner}}
      else
        quarantine = "#{lock_dir}.stale.#{run_id}.#{System.unique_integer([:positive])}"

        case File.rename(lock_dir, quarantine) do
          :ok ->
            File.rm_rf(quarantine)
            do_acquire(root, cover_dir, lock_dir, run_id, attempts - 1)

          {:error, _reason} ->
            do_acquire(root, cover_dir, lock_dir, run_id, attempts - 1)
        end
      end
    else
      do_acquire(root, cover_dir, lock_dir, run_id, attempts - 1)
    end
  end

  defp owner_metadata(run_id) do
    os_pid = System.pid()

    %{
      "run_id" => run_id,
      "os_pid" => os_pid,
      "boot_id" => boot_id(),
      "start_time" => process_start_time(os_pid)
    }
  end

  defp read_owner(lock_dir) do
    case File.read(Path.join(lock_dir, @owner_file)) do
      {:ok, body} ->
        try do
          JSON.decode!(body)
        rescue
          _ -> nil
        end

      {:error, _reason} ->
        nil
    end
  end

  defp owner_alive?(owner) when is_map(owner) do
    pid = owner["os_pid"]
    expected_start = owner["start_time"]
    expected_boot = owner["boot_id"]

    is_binary(pid) and is_binary(expected_start) and is_binary(expected_boot) and
      expected_boot == boot_id() and process_start_time(pid) == expected_start
  end

  defp owner_alive?(_owner), do: false

  defp boot_id do
    case File.read(@boot_id_path) do
      {:ok, body} -> String.trim(body)
      {:error, _reason} -> "unknown-boot"
    end
  end

  defp process_start_time(pid) when is_binary(pid) do
    case File.read("/proc/#{pid}/stat") do
      {:ok, stat} ->
        case String.split(stat, ") ", parts: 2) do
          [_pid_and_comm, rest] ->
            case String.split(rest) do
              fields when length(fields) > 19 -> Enum.at(fields, 19)
              _ -> nil
            end

          _ ->
            nil
        end

      {:error, _reason} ->
        nil
    end
  end

  @doc false
  @spec process_alive?(String.t()) :: boolean()
  def process_alive?(pid) when is_binary(pid) do
    not is_nil(process_start_time(pid))
  end
end
