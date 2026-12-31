defmodule Hering.SourcePath do
  @moduledoc false

  @doc false
  def lstat(root, relative) do
    root = Path.expand(root)

    case File.lstat(root) do
      {:ok, %{type: :directory}} -> walk(root, Path.split(relative), "")
      {:ok, %{type: :symlink}} -> {:error, {:invalid_root, :symlink}}
      {:ok, _other} -> {:error, :enotdir}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc false
  def read_regular(root, relative) do
    with {:ok, %{type: :regular}} <- lstat(root, relative) do
      File.read(Path.join(root, relative))
    else
      {:ok, _other} -> {:error, :not_regular_file}
      {:error, _reason} = error -> error
    end
  end

  defp walk(parent, [part | rest], prefix) do
    path = Path.join(parent, part)
    relative = if prefix == "", do: part, else: Path.join(prefix, part)

    case File.lstat(path) do
      {:ok, %{type: :symlink}} -> {:error, {:symlink_source, relative}}
      {:ok, stat} when rest == [] -> {:ok, stat}
      {:ok, %{type: :directory}} -> walk(path, rest, relative)
      {:ok, _other} -> {:error, :enotdir}
      {:error, reason} -> {:error, reason}
    end
  end
end
