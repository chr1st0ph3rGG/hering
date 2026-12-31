defmodule Hering.Execution.PublicationLock do
  @moduledoc """
  Cross-process exclusive ownership of the default report publication target.

  Ownership is a kernel-managed exclusive bind of a Linux abstract Unix domain
  socket derived from the expanded project root path. Binding is atomic, the kernel
  releases the name when the owning process or BEAM exits, and no filesystem
  path is unlinked or renamed during acquisition or release. A dedicated lock
  holder process owns the socket for the lifetime of the handle; a metadata
  directory under `cover/.hering-publish.lock` carries owner diagnostics and is
  written or removed only while the exclusive socket binding is held.

  Unsupported platforms or socket failures fail visibly instead of falling back
  to stale filesystem reclaim. Ownership is same-host and Linux only; a shared
  filesystem across hosts is not coordinated.
  """

  @lock_dir_name ".hering-publish.lock"
  @owner_file "owner.json"
  @lock_id_file ".lock_id"
  @socket_prefix "hering-publish-"
  @boot_id_path "/proc/sys/kernel/random/boot_id"
  @busy_metadata_timeout_ms 1_000
  @holder_tag :hering_lock_holder

  @type t :: %__MODULE__{
          root: String.t(),
          run_id: String.t(),
          lock_dir: String.t(),
          holder: pid(),
          lock_id: String.t()
        }
  defstruct [:root, :run_id, :lock_dir, :holder, :lock_id]

  @spec lock_path(String.t()) :: String.t()
  def lock_path(root) when is_binary(root) do
    Path.join([root, "cover", @lock_dir_name])
  end

  @spec acquire(String.t(), String.t()) ::
          {:ok, t()} | {:error, {:publish_busy, map()}} | {:error, term()}
  def acquire(root, run_id) when is_binary(root) and is_binary(run_id) do
    cover_dir = Path.join(root, "cover")
    lock_dir = lock_path(root)
    lock_id = new_lock_id()

    case start_holder(root, cover_dir, lock_dir, run_id, lock_id) do
      {:ok, holder} ->
        {:ok,
         %__MODULE__{
           root: root,
           run_id: run_id,
           lock_dir: lock_dir,
           holder: holder,
           lock_id: lock_id
         }}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @spec release(t()) :: :ok
  def release(%__MODULE__{holder: holder, lock_id: lock_id}) do
    if holder_alive?(holder, lock_id) do
      request = make_ref()
      monitor = Process.monitor(holder)
      send(holder, {:release, self(), request})

      receive do
        {:released, ^request} ->
          Process.demonitor(monitor, [:flush])
          :ok

        {:DOWN, ^monitor, :process, _pid, _reason} ->
          :ok
      after
        5_000 ->
          Process.demonitor(monitor, [:flush])
          :ok
      end
    else
      :ok
    end
  end

  @spec owner(String.t()) :: map() | nil
  def owner(root) when is_binary(root) do
    root |> lock_path() |> read_owner()
  end

  @doc false
  @spec process_alive?(String.t()) :: boolean()
  def process_alive?(pid) when is_binary(pid) do
    not is_nil(process_start_time(pid))
  end

  @doc false
  @spec process_alive?(String.t(), String.t() | nil) :: boolean()
  def process_alive?(pid, expected_start) when is_binary(pid) do
    start = process_start_time(pid)

    start != nil and
      (is_nil(expected_start) or expected_start == "" or start == expected_start)
  end

  defp start_holder(root, cover_dir, lock_dir, run_id, lock_id) do
    caller = self()
    ref = make_ref()

    holder =
      spawn(fn ->
        holder_start(caller, ref, root, cover_dir, lock_dir, run_id, lock_id)
      end)

    receive do
      {^ref, :ok} ->
        {:ok, holder}

      {^ref, {:error, reason}} ->
        {:error, reason}
    after
      5_000 ->
        Process.exit(holder, :kill)
        {:error, {:lock_failed, "lock holder startup timed out"}}
    end
  end

  defp holder_start(caller, ref, root, _cover_dir, lock_dir, run_id, lock_id) do
    Process.put(@holder_tag, lock_id)

    case open_socket() do
      {:ok, socket} ->
        case bind_socket(socket, root) do
          :ok ->
            case initialize_lock(lock_dir, run_id, lock_id) do
              :ok ->
                send(caller, {ref, :ok})
                holder_loop(lock_dir, run_id, lock_id, socket)

              {:error, reason} ->
                safe_close_socket(socket)
                send(caller, {ref, {:error, reason}})
            end

          {:error, :eaddrinuse} ->
            safe_close_socket(socket)
            owner = wait_for_busy_owner(lock_dir, @busy_metadata_timeout_ms)
            send(caller, {ref, {:error, {:publish_busy, owner}}})

          {:error, reason} ->
            safe_close_socket(socket)
            send(caller, {ref, {:error, {:lock_failed, reason}}})
        end

      {:error, reason} ->
        send(caller, {ref, {:error, {:lock_failed, reason}}})
    end
  end

  defp holder_loop(lock_dir, run_id, lock_id, socket) do
    receive do
      {:release, caller, request} ->
        if owned_lock_dir?(lock_dir, run_id, lock_id) do
          File.rm_rf(lock_dir)
        end

        safe_close_socket(socket)
        send(caller, {:released, request})
        :ok
    end
  end

  defp holder_alive?(holder, lock_id) when is_pid(holder) do
    with true <- Process.alive?(holder),
         {:dictionary, dictionary} <- Process.info(holder, :dictionary) do
      Keyword.get(dictionary, @holder_tag) == lock_id
    else
      _other -> false
    end
  end

  defp holder_alive?(_holder, _lock_id), do: false

  defp owned_lock_dir?(lock_dir, run_id, lock_id) do
    read_file_trimmed(Path.join(lock_dir, @lock_id_file)) == lock_id and
      match?(%{"run_id" => ^run_id}, read_owner(lock_dir))
  end

  defp open_socket do
    case :socket.open(:local, :stream, :default) do
      {:ok, socket} -> {:ok, socket}
      {:error, reason} -> {:error, {:socket_open_failed, reason}}
    end
  end

  defp bind_socket(socket, root) do
    case :socket.bind(socket, %{family: :local, path: socket_name(root)}) do
      :ok -> :ok
      {:error, :eaddrinuse} -> {:error, :eaddrinuse}
      {:error, reason} -> {:error, {:socket_bind_failed, reason}}
    end
  end

  defp socket_name(root) do
    digest =
      :crypto.hash(:sha256, Path.expand(root))
      |> Base.encode16(case: :lower)

    <<0, @socket_prefix::binary, digest::binary>>
  end

  defp initialize_lock(lock_dir, run_id, lock_id) do
    File.mkdir_p!(Path.dirname(lock_dir))
    # The exclusive socket binding is held; any existing metadata directory is
    # from a previous owner and can be replaced without a reclaim race.
    File.rm_rf!(lock_dir)
    File.mkdir_p!(lock_dir)
    write_file_atomic!(Path.join(lock_dir, @lock_id_file), lock_id <> "\n")

    write_file_atomic!(
      Path.join(lock_dir, @owner_file),
      JSON.encode!(owner_metadata(run_id)) <> "\n"
    )

    :ok
  rescue
    exception ->
      File.rm_rf(lock_dir)
      {:error, {:lock_failed, Exception.message(exception)}}
  catch
    kind, reason ->
      File.rm_rf(lock_dir)
      {:error, {:lock_failed, "#{kind}: #{inspect(reason)}"}}
  end

  defp write_file_atomic!(path, body) do
    tmp = path <> ".tmp." <> Integer.to_string(System.unique_integer([:positive]))
    File.write!(tmp, body)
    File.rename!(tmp, path)
  end

  defp wait_for_busy_owner(lock_dir, timeout_ms) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    do_wait_for_busy_owner(lock_dir, deadline, nil)
  end

  defp do_wait_for_busy_owner(lock_dir, deadline, last_owner) do
    owner = read_owner(lock_dir)

    cond do
      is_map(owner) and owner_alive?(owner) ->
        owner

      System.monotonic_time(:millisecond) >= deadline ->
        last_owner || owner || %{"reason" => "publication lock held by another process"}

      true ->
        Process.sleep(10)
        do_wait_for_busy_owner(lock_dir, deadline, owner || last_owner)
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

  defp read_file_trimmed(path) do
    case File.read(path) do
      {:ok, body} -> String.trim(body)
      {:error, _reason} -> nil
    end
  end

  defp owner_alive?(owner) when is_map(owner) do
    pid = owner["os_pid"]
    expected_start = owner["start_time"]
    expected_boot = owner["boot_id"]

    is_binary(pid) and is_binary(expected_start) and is_binary(expected_boot) and
      expected_boot == boot_id() and process_start_time(pid) == expected_start
  end

  defp boot_id do
    case File.read(@boot_id_path) do
      {:ok, body} -> String.trim(body)
      {:error, _reason} -> "unknown-boot"
    end
  end

  defp process_start_time(pid) when is_binary(pid) do
    if Regex.match?(~r/\A[1-9][0-9]*\z/, pid) do
      read_process_start_time(pid)
    else
      nil
    end
  end

  defp read_process_start_time(pid) do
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

  defp new_lock_id do
    "lock_" <> Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false)
  end

  defp safe_close_socket(socket) do
    _ = :socket.close(socket)
    :ok
  rescue
    _ -> :ok
  catch
    _, _ -> :ok
  end
end
