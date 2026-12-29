defmodule Hering do
  @moduledoc """
  Independent source-level coverage for Elixir.

  This module only exposes package metadata. Coverage inventories, reports,
  instrumentation and gates live in their own `Hering.*` modules.
  """

  @version "0.1.0"

  @doc """
  Returns the Hering version as a semantic version string.
  """
  @spec version() :: String.t()
  def version, do: @version
end
