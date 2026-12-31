defmodule Hering.Export.Html do
  @moduledoc """
  Self-contained HTML projection of a canonical Hering report and its sources.

  Verifies provenance against the supplied source root before reading source
  text and checks the embedded bytes against each recorded SHA-256. No
  coverage is collected or modified. The HTML contains source code: review
  its scope before publishing it outside your organization.
  """

  alias Hering.Report

  @spec render(map(), Path.t()) :: binary()
  def render(report, source_root) do
    report = Report.validate!(report)

    case Report.verify_sources(report, source_root) do
      :ok ->
        :ok

      {:error, reason} ->
        raise ArgumentError, "cannot verify HTML report sources: #{inspect(reason)}"
    end

    sources =
      Map.new(report["files"], fn %{"path" => path, "sha256" => sha} ->
        full_path = Path.join(source_root, path)
        reject_symlink_components!(source_root, path)
        content = File.read!(full_path)

        unless String.valid?(content) and Report.file(path, content)["sha256"] == sha do
          raise ArgumentError, "source changed or is not valid UTF-8: #{path}"
        end

        {path, content}
      end)

    # Javascript numbers cannot represent all BEAM integers exactly. Serialize
    # hit counts as decimal strings in this display-only projection.
    display_report =
      report
      |> Map.delete("result")
      |> Map.update!("sites", fn sites ->
        Enum.map(sites, &Map.update!(&1, "hits", fn hits -> Integer.to_string(hits) end))
      end)

    payload =
      %{"report" => display_report, "sources" => sources}
      |> JSON.encode!()
      |> String.replace("<", "\\u003c")

    template = Application.app_dir(:hering, "priv/hering/report.html") |> File.read!()
    String.replace(template, "__HERING_REPORT_DATA__", payload, global: false)
  end

  defp reject_symlink_components!(root, path) do
    _ =
      Enum.reduce(Path.split(path), Path.expand(root), fn segment, parent ->
        current = Path.join(parent, segment)

        case File.lstat!(current) do
          %{type: :symlink} -> raise ArgumentError, "symlink in HTML report source: #{path}"
          _ -> current
        end
      end)

    :ok
  end
end
