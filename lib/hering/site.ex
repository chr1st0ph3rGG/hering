defmodule Hering.Site do
  @moduledoc """
  A single coverage site in the canonical inventory.

  `outcome` is `nil` for metrics without outcomes (line, statement, function)
  and a non-empty string for outcome metrics (branch, condition), such as
  `"then"`, `"else"`, `"evaluated"`, `"skipped"`, `"true"` or `"false"`.
  """

  @kinds ~w(line statement function branch condition)

  @enforce_keys [:id, :file, :line, :column, :kind, :outcome, :hits]
  defstruct [:id, :file, :line, :column, :kind, :outcome, :hits]

  @type t :: %__MODULE__{
          id: String.t(),
          file: String.t(),
          line: pos_integer(),
          column: pos_integer(),
          kind: String.t(),
          outcome: String.t() | nil,
          hits: non_neg_integer()
        }

  @doc "All valid site kinds in canonical summary order."
  @spec kinds() :: [String.t()]
  def kinds, do: @kinds

  @doc """
  Builds a deterministic site ID from source coordinates.

  The ID depends only on the site position, kind and outcome (plus an explicit
  ordinal for repeated sites at the same location), never on runtime state,
  absolute paths or inventory order.
  """
  @spec id(
          String.t(),
          String.t(),
          pos_integer(),
          pos_integer(),
          String.t() | nil,
          non_neg_integer()
        ) ::
          String.t()
  def id(kind, file, line, column, outcome \\ nil, ordinal \\ 0)
      when kind in @kinds and is_binary(file) and is_integer(line) and is_integer(column) and
             (is_nil(outcome) or is_binary(outcome)) and is_integer(ordinal) and ordinal >= 0 do
    base = "#{kind}:#{file}:#{line}:#{column}:#{outcome || "-"}"

    if ordinal == 0 do
      base
    else
      base <> "/" <> Integer.to_string(ordinal)
    end
  end
end
