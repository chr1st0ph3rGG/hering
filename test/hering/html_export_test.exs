defmodule Hering.HtmlExportTest do
  use ExUnit.Case, async: true

  alias Hering.Export.Html
  alias Hering.Report

  @source_path "lib/demo.ex"
  @source """
  defmodule Demo do
    def run(flag), do: if(flag, do: :yes, else: :no)
    # </script><script>window.injected = true</script>
  end
  """

  setup do
    root = Path.join(System.tmp_dir!(), "hering_html_#{System.unique_integer([:positive])}")
    path = Path.join(root, @source_path)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, @source)
    on_exit(fn -> File.rm_rf!(root) end)

    sites = [
      site("line", 2, 1, nil, 9_007_199_254_740_993),
      site("statement", 2, 5, nil, 9_007_199_254_740_993),
      site("branch", 2, 22, "then", 1),
      site("branch", 2, 22, "else", 0)
    ]

    unsupported = [
      %{
        "file" => @source_path,
        "line" => 2,
        "column" => 18,
        "kind" => "condition",
        "reason" => "unknown <predicate>"
      }
    ]

    completeness = %{
      "line" => "complete",
      "statement" => "complete",
      "function" => "unknown",
      "branch" => "complete",
      "condition" => "incomplete"
    }

    report =
      [Report.file(@source_path, @source)]
      |> Report.build(sites, unsupported, [], completeness)
      |> Report.put_provenance(%{"mode" => "files", "files" => [@source_path]})

    %{root: root, path: path, report: report}
  end

  test "embeds exact display data and verified source safely", %{root: root, report: report} do
    html = Html.render(report, root)
    assert html == Html.render(report, root)
    assert html =~ "<title>Hering"
    assert html =~ ~s(href="https://github.com/chr1st0ph3rGG/hering")
    refute html =~ "</script><script>window.injected"

    [_, json] =
      Regex.run(~r/<script type="application\/json" id="hering-data">(.*?)<\/script>/s, html)

    payload = JSON.decode!(json)

    assert payload["sources"][@source_path] == @source
    assert payload["report"]["summary"] == report["summary"]
    assert payload["report"]["completeness"] == report["completeness"]
    assert payload["report"]["unsupported"] == report["unsupported"]
    assert payload["report"]["summary"]["function"]["percent"] == nil
    assert Enum.any?(payload["report"]["sites"], &(&1["hits"] == "9007199254740993"))
    assert Enum.any?(payload["report"]["sites"], &(&1["outcome"] == "else" and &1["hits"] == "0"))
  end

  test "rejects stale or unverified evidence", %{root: root, path: path, report: report} do
    assert_raise ArgumentError, fn -> Html.render(%{}, root) end

    assert_raise ArgumentError, ~r/missing_provenance/, fn ->
      Html.render(Map.delete(report, "provenance"), root)
    end

    File.write!(path, @source <> "# changed\n")
    assert_raise ArgumentError, ~r/source_hash_mismatch/, fn -> Html.render(report, root) end
  end

  test "CLI renders an existing report", %{root: root, report: report} do
    input = Path.join(root, "hering.json")
    output = Path.join(root, "hering.html")
    File.write!(input, JSON.encode!(report))

    Mix.Tasks.Hering.Html.run(["--report", input, "--source-root", root, "--out", output])

    assert File.read!(output) == Html.render(report, root)
    assert JSON.decode!(File.read!(input)) == report
  end

  defp site(kind, line, column, outcome, hits) do
    %{
      "id" => "#{kind}:#{@source_path}:#{line}:#{column}:#{outcome}",
      "file" => @source_path,
      "line" => line,
      "column" => column,
      "kind" => kind,
      "outcome" => outcome,
      "hits" => hits
    }
  end
end
