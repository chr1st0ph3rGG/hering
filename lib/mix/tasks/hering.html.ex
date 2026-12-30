defmodule Mix.Tasks.Hering.Html do
  @shortdoc "Renders an existing Hering coverage report as standalone HTML"
  @moduledoc """
  Generates self-contained HTML from an existing canonical JSON report.

      mix hering.html
      mix hering.html --report cover/hering.json --source-root . --out cover/hering.html

  Does not run tests or instrument code. Source provenance must match the
  supplied root. The HTML embeds the verified original source text, so check
  the report's scope before publishing it.
  """

  use Mix.Task

  @impl Mix.Task
  def run(args) do
    {opts, rest, invalid} =
      OptionParser.parse(args, strict: [report: :string, source_root: :string, out: :string])

    if rest != [] or invalid != [] do
      Mix.raise("usage: mix hering.html [--report FILE] [--source-root DIR] [--out FILE.html]")
    end

    report_path = Keyword.get(opts, :report, "cover/hering.json")
    source_root = Keyword.get(opts, :source_root, File.cwd!())
    out = Keyword.get(opts, :out, "cover/hering.html")

    if Path.extname(out) != ".html" or Path.expand(out) == Path.expand(report_path) do
      Mix.raise("HTML output must be a separate .html file")
    end

    try do
      report = report_path |> File.read!() |> JSON.decode!()
      html = Hering.Export.Html.render(report, source_root)
      File.mkdir_p!(Path.dirname(out))
      write_atomically!(out, html)
      Mix.shell().info("Hering HTML report: #{out}")
    rescue
      exception -> Mix.raise("hering.html: #{Exception.message(exception)}")
    end
  end

  defp write_atomically!(path, html) do
    temporary =
      Path.join(
        Path.dirname(path),
        ".hering-html-" <> Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)
      )

    try do
      File.write!(temporary, html, [:binary, :exclusive])
      File.rename!(temporary, path)
    after
      File.rm(temporary)
    end
  end
end
