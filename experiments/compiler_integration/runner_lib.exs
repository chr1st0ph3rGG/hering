defmodule HeringSpike.JsonSafe do
  @moduledoc false

  def convert(value) when is_tuple(value) do
    value |> Tuple.to_list() |> Enum.map(&convert/1)
  end

  def convert(value) when is_map(value) do
    Map.new(value, fn {key, val} -> {key_string(key), convert(val)} end)
  end

  def convert(value) when is_list(value), do: Enum.map(value, &convert/1)
  def convert(value) when is_atom(value) and value not in [nil, true, false], do: Atom.to_string(value)
  def convert(value), do: value

  defp key_string(key) when is_binary(key), do: key
  defp key_string(key) when is_atom(key), do: Atom.to_string(key)
  defp key_string(key) when is_integer(key), do: Integer.to_string(key)
  defp key_string(key), do: inspect(key)
end

defmodule HeringSpike.Runner do
  @moduledoc false

  @root Path.expand("../..", __DIR__)

  def root, do: @root

  def run_case(fixture_rel, module_name, scenarios, mode, opts \\ []) do
    out_dir = Keyword.get(opts, :out_dir) || Path.join(System.tmp_dir!(), "hering_spike")
    File.mkdir_p!(out_dir)
    out_path = Path.join(out_dir, "case_#{System.unique_integer([:positive])}.term")
    trace? = Keyword.get(opts, :trace, false)
    ebin = System.get_env("HERING_SPIKE_EBIN") || Path.join(@root, "_build/dev/lib/hering/ebin")
    elixir_bin = System.get_env("ELIXIR_BIN") || System.find_executable("elixir")

    env = [
      {"HERING_SPIKE_MODE", Atom.to_string(mode)},
      {"HERING_SPIKE_FILE", fixture_rel},
      {"HERING_SPIKE_SOURCE", Path.expand(fixture_rel, @root)},
      {"HERING_SPIKE_MODULE", module_name},
      {"HERING_SPIKE_SCENARIOS", Enum.join(scenarios, ",")},
      {"HERING_SPIKE_OUT", out_path},
      {"HERING_SPIKE_EBIN", ebin},
      {"HERING_SPIKE_TRACE", if(trace?, do: "1", else: "0")}
    ]

    {output, status} =
      System.cmd(elixir_bin, [Path.join(__DIR__, "case_runner.exs")],
        cd: @root,
        env: env,
        stderr_to_stdout: true
      )

    result =
      if File.exists?(out_path) do
        out_path |> File.read!() |> Base.decode64!() |> :erlang.binary_to_term()
      else
        %{runner_error: :missing_result, output: output, exit_status: status}
      end

    File.rm(out_path)
    %{result: result, output: output, exit_status: status}
  end
end
