defmodule HeringDialyzerReview do
  @moduledoc false

  @doc "Match only the reviewed compiler-generated line-1 diagnostic, with exact source and runtime."
  def review(warnings, %{"schema_version" => 1, "runtime" => expected, "reviews" => reviews}, root, runtime)
      when is_list(warnings) and is_list(reviews) and is_map(expected) do
    allowances =
      Enum.reduce(reviews, %{}, fn review, acc ->
        %{"file" => file, "source_sha256" => sha, "functions" => functions, "reason" => reason} = review

        unless is_binary(file) and String.starts_with?(file, "lib/") and
                 Path.type(file) == :relative and ".." not in Path.split(file) and
                 is_binary(sha) and Regex.match?(~r/\A[0-9a-f]{64}\z/, sha) and
                 is_list(functions) and functions != [] and Enum.all?(functions, &is_binary/1) and
                 is_binary(reason) and reason != "" and not Map.has_key?(acc, file) do
          raise ArgumentError, "invalid or duplicate Dialyzer review entry"
        end

        actual_sha = :crypto.hash(:sha256, File.read!(Path.join(root, file))) |> Base.encode16(case: :lower)
        count = if actual_sha == sha and expected == runtime, do: length(functions), else: 0
        Map.put(acc, file, count)
      end)

    {unreviewed, _remaining, matched} =
      Enum.reduce(warnings, {[], allowances, 0}, fn warning, {pending, remaining, matched} ->
        case reviewed_file(warning) do
          {:ok, file} ->
            case Map.get(remaining, file, 0) do
              count when count > 0 ->
                {pending, Map.put(remaining, file, count - 1), matched + 1}

              _ ->
                {[warning | pending], remaining, matched}
            end

          :not_reviewed ->
            {[warning | pending], remaining, matched}
        end
      end)

    {matched, Enum.reverse(unreviewed)}
  end

  defp reviewed_file({:warn_matching, {file, 1}, {:pattern_match, [~c"pattern 'false'", ~c"'true'"]}})
       when is_list(file) do
    {:ok, List.to_string(file)}
  end

  defp reviewed_file(_warning), do: :not_reviewed

  def runtime do
    %{
      "elixir" => System.version(),
      "otp" => to_string(:erlang.system_info(:otp_release)),
      "erts" => to_string(:erlang.system_info(:version))
    }
  end

  def run(plt, root) do
    files = Path.wildcard(Path.join(root, "_build/dev/lib/hering/ebin/*.beam"))
    if files == [], do: raise("No Hering BEAM files")

    # Use relative BEAM paths so the emitted source locations are canonical.
    files = Enum.map(files, &Path.relative_to(&1, root))

    warnings =
      :dialyzer.run(
        files: Enum.map(files, &String.to_charlist/1),
        init_plt: String.to_charlist(plt),
        get_warnings: true
      )

    baseline = root |> Path.join(".dialyzer-review.json") |> File.read!() |> JSON.decode!()
    {matched, unreviewed} = review(warnings, baseline, root, runtime())

    Enum.each(unreviewed, fn warning ->
      IO.puts(:dialyzer.format_warning(warning))
    end)

    IO.puts("Dialyzer: #{matched} reviewed, #{length(unreviewed)} new/changed.")
    if unreviewed != [], do: System.halt(2)
  end
end
