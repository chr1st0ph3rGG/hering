defmodule Hering.GateTest do
  use ExUnit.Case, async: false

  alias Hering.{Gate, Report, Session}
  alias Hering.Export.Cobertura
  alias Hering.Export.Lcov

  @demo_file %{"path" => "lib/demo.ex", "sha256" => String.duplicate("a", 64)}
  @build_source_file "lib/hering/site.ex"
  @metrics ~w(line statement function branch condition)

  defp report(metrics, unsupported \\ []) do
    sites =
      Enum.flat_map(metrics, fn {metric, {covered, total}} ->
        metric = to_string(metric)

        if total > 0 do
          for index <- 1..total do
            outcome =
              if metric in ["branch", "condition"], do: "#{metric}_#{index}", else: nil

            %{
              "id" => "#{metric}:#{index}",
              "file" => "lib/demo.ex",
              "line" => index,
              "column" => 1,
              "kind" => metric,
              "outcome" => outcome,
              "hits" => if(index <= covered, do: 1, else: 0)
            }
          end
        else
          []
        end
      end)

    completeness =
      Map.new(@metrics, fn metric ->
        state =
          if Enum.any?(unsupported, &(&1["kind"] == metric)), do: "incomplete", else: "complete"

        {metric, state}
      end)

    Report.build([@demo_file], sites, unsupported, [], completeness)
    |> Report.put_provenance(%{"mode" => "files", "files" => [@demo_file["path"]]})
  end

  defp below_boundary_report do
    total = 100_000
    covered = 94_999

    sites =
      for index <- 1..total do
        %{
          "id" => "branch:#{index}",
          "file" => "lib/demo.ex",
          "line" => index,
          "column" => 1,
          "kind" => "branch",
          "outcome" => "branch_#{index}",
          "hits" => if(index <= covered, do: 1, else: 0)
        }
      end

    %{
      "schema_version" => 1,
      "files" => [@demo_file],
      "sites" => sites,
      "unsupported" => [],
      "excluded" => [],
      "completeness" => Map.new(~w(line statement function branch condition), &{&1, "complete"}),
      "summary" => %{
        "line" => %{"covered" => 0, "total" => 0, "percent" => nil},
        "statement" => %{"covered" => 0, "total" => 0, "percent" => nil},
        "function" => %{"covered" => 0, "total" => 0, "percent" => nil},
        "branch" => %{
          "covered" => covered,
          "total" => total,
          "percent" => 100 * covered / total
        },
        "condition" => %{"covered" => 0, "total" => 0, "percent" => nil}
      }
    }
  end

  defp unsupported_entry(kind) do
    %{
      "file" => "lib/demo.ex",
      "line" => 1,
      "column" => 1,
      "kind" => kind,
      "reason" => "test unsupported"
    }
  end

  describe "thresholds" do
    @tag timeout: 180_000
    test "95% exact boundary passes and 94.999% fails without rounding" do
      exact = report(%{"branch" => {19, 20}})

      assert {:ok, result} =
               Gate.evaluate(exact, %{thresholds: %{"branch" => 95}, required: ["branch"]})

      assert result["passed"]
      assert result["failures"] == []
      assert result["metrics"]["branch"]["covered"] == 19
      assert result["metrics"]["branch"]["total"] == 20
      assert result["metrics"]["branch"]["passed"]

      assert {:ok, _} = Gate.evaluate(exact, %{thresholds: %{branch: "95"}})
      assert {:ok, _} = Gate.evaluate(exact, %{thresholds: %{"branch" => "95.0"}})
      assert {:ok, _} = Gate.evaluate(exact, %{thresholds: %{"branch" => "95%"}})
      assert {:ok, _} = Gate.evaluate(exact, %{thresholds: %{"branch" => 94.999}})

      below = below_boundary_report()

      assert {:error, result} = Gate.evaluate(below, %{thresholds: %{"branch" => 95}})
      refute result["passed"]
      assert result["metrics"]["branch"]["percent"] == 94.999

      assert [failure] = result["failures"]
      assert failure["metric"] == "branch"
      assert failure["reason"] == "threshold_not_met"

      assert {:error, _} = Gate.evaluate(exact, %{thresholds: %{"branch" => 95.001}})

      two_thirds = report(%{"branch" => {2, 3}})
      assert {:ok, _} = Gate.evaluate(two_thirds, %{thresholds: %{"branch" => "66.66"}})
      assert {:error, _} = Gate.evaluate(two_thirds, %{thresholds: %{"branch" => "66.67"}})
    end

    test "all metrics are checked independently" do
      input =
        report(%{
          "line" => {100, 100},
          "statement" => {94, 100},
          "function" => {100, 100},
          "branch" => {100, 100},
          "condition" => {100, 100}
        })

      assert {:error, result} =
               Gate.evaluate(input, %{
                 thresholds: %{
                   "line" => 95,
                   "statement" => 95,
                   "function" => 95,
                   "branch" => 95,
                   "condition" => 95
                 }
               })

      assert [%{"metric" => "statement", "reason" => "threshold_not_met"}] =
               result["failures"]

      assert result["metrics"]["line"]["passed"]
      refute result["metrics"]["statement"]["passed"]
    end
  end

  describe "completeness and unsupported coverage" do
    test "missing summary metric is rejected as an invalid report" do
      report =
        report(%{"branch" => {1, 1}})
        |> update_in(["summary"], &Map.delete(&1, "branch"))

      assert_raise ArgumentError, ~r/summary/i, fn ->
        Gate.evaluate(report, %{required: ["branch"]})
      end
    end

    test "valid required metric with zero denominator fails unless explicitly allowed" do
      empty = report(%{})

      assert {:error, result} = Gate.evaluate(empty, %{required: ["branch"]})
      assert [%{"metric" => "branch", "reason" => "zero_denominator"}] = result["failures"]
      refute result["metrics"]["branch"]["passed"]

      assert {:ok, result} =
               Gate.evaluate(empty, %{required: ["branch"], allow_zero_denominator: true})

      assert result["passed"]
    end

    test "required metric with unsupported locations is incomplete" do
      input = report(%{"branch" => {1, 1}}, [unsupported_entry("branch")])

      assert {:error, result} = Gate.evaluate(input, %{thresholds: %{"branch" => 50}})
      assert [%{"metric" => "branch", "reason" => "incomplete_metric"}] = result["failures"]
    end

    test "strict unsupported rejects any unsupported entry unless disabled" do
      input = report(%{"line" => {10, 10}}, [unsupported_entry("condition")])

      assert {:error, result} = Gate.evaluate(input, %{thresholds: %{"line" => 50}})

      assert [%{"metric" => "condition", "reason" => "unsupported_coverage"}] =
               result["failures"]

      assert result["unsupported"] == 1

      assert {:ok, result} =
               Gate.evaluate(input, %{
                 thresholds: %{"line" => 50},
                 strict_unsupported: false
               })

      assert result["passed"]
    end
  end

  describe "zero denominator" do
    test "strict zero denominator fails unless explicitly allowed" do
      empty = report(%{"branch" => {0, 0}})

      assert {:error, result} = Gate.evaluate(empty, %{thresholds: %{"branch" => 95}})
      assert [%{"metric" => "branch", "reason" => "zero_denominator"}] = result["failures"]

      assert {:ok, result} =
               Gate.evaluate(empty, %{
                 thresholds: %{"branch" => 95},
                 allow_zero_denominator: true
               })

      assert result["passed"]
      assert result["metrics"]["branch"]["percent"] == nil

      assert {:ok, _} =
               Gate.evaluate(empty, %{
                 required: ["branch"],
                 allow_zero_denominator: ["branch"]
               })

      assert {:ok, _} =
               Gate.evaluate(empty, %{
                 thresholds: %{"branch" => 95},
                 allow_zero_denominator: %{"branch" => true}
               })

      two_metrics = report(%{"branch" => {0, 0}, "line" => {0, 0}})

      assert {:error, result} =
               Gate.evaluate(two_metrics, %{
                 required: ["branch", "line"],
                 allow_zero_denominator: ["branch"]
               })

      assert [%{"metric" => "line", "reason" => "zero_denominator"}] = result["failures"]
    end
  end

  describe "fail-closed report validation" do
    test "rejects malformed or missing inventory regardless of lenient policy" do
      base = report(%{"branch" => {1, 1}})
      policy = %{thresholds: %{"branch" => 95}, required: ["branch"]}
      assert {:ok, _} = Gate.evaluate(base, policy)

      lenient = %{
        thresholds: %{"branch" => 95},
        required: ["branch"],
        strict_unsupported: false,
        allow_zero_denominator: true
      }

      mutations = [
        fn r -> Map.delete(r, "sites") end,
        fn r -> Map.put(r, "sites", nil) end,
        fn r -> Map.put(r, "sites", %{}) end,
        fn r -> Map.put(r, "sites", "not a list") end,
        fn r -> Map.delete(r, "unsupported") end,
        fn r -> Map.put(r, "unsupported", nil) end,
        fn r -> Map.delete(r, "excluded") end,
        fn r -> Map.put(r, "excluded", %{}) end,
        fn r -> Map.update!(r, "summary", &Map.delete(&1, "branch")) end,
        fn r -> put_in(r, ["summary", "branch", "total"], 99) end,
        fn r -> put_in(r, ["summary", "branch", "covered"], 0) end,
        fn r -> put_in(r, ["summary", "branch", "percent"], 99.0) end,
        fn r -> Map.delete(r, "schema_version") end,
        fn r -> Map.put(r, "schema_version", 2) end
      ]

      for mutate <- mutations do
        mutant = mutate.(base)

        assert_raise ArgumentError, fn -> Gate.evaluate(mutant, policy) end
        assert_raise ArgumentError, fn -> Gate.evaluate(mutant, lenient) end
      end

      duplicate = Map.update!(base, "sites", fn sites -> sites ++ [hd(sites)] end)

      assert_raise ArgumentError, ~r/duplicate site id/i, fn ->
        Gate.evaluate(duplicate, policy)
      end

      invented =
        Map.update!(base, "sites", fn sites ->
          Enum.map(sites, fn site -> Map.put(site, "hits", 0) end)
        end)
        |> Map.update!("summary", fn summary ->
          Map.put(summary, "branch", %{"covered" => 1, "total" => 1, "percent" => 100.0})
        end)

      assert_raise ArgumentError, ~r/inconsistent with sites/i, fn ->
        Gate.evaluate(invented, policy)
      end
    end

    test "valid half-covered report is a gate failure, valid fully covered report passes" do
      half = report(%{"branch" => {1, 2}})

      assert {:error, result} =
               Gate.evaluate(half, %{thresholds: %{"branch" => 95}, required: ["branch"]})

      refute result["passed"]
      assert [%{"metric" => "branch", "reason" => "threshold_not_met"}] = result["failures"]

      covered = report(%{"branch" => {2, 2}})

      assert {:ok, result} =
               Gate.evaluate(covered, %{thresholds: %{"branch" => 95}, required: ["branch"]})

      assert result["passed"]
    end
  end

  describe "validation" do
    test "invalid policies and report entries raise ArgumentError" do
      input = report(%{"branch" => {1, 1}})

      assert_raise ArgumentError, ~r/unknown metric/i, fn ->
        Gate.evaluate(input, %{thresholds: %{"bogus" => 95}})
      end

      assert_raise ArgumentError, ~r/invalid threshold/i, fn ->
        Gate.evaluate(input, %{thresholds: %{"branch" => "ninety"}})
      end

      assert_raise ArgumentError, ~r/allow_zero/i, fn ->
        Gate.evaluate(input, %{allow_zero_denominator: :maybe})
      end

      malformed_summary =
        input
        |> put_in(["summary", "branch"], %{"covered" => 2, "total" => 1, "percent" => 200.0})

      assert_raise ArgumentError, ~r/summary/i, fn ->
        Gate.evaluate(malformed_summary, %{required: ["branch"]})
      end

      assert_raise ArgumentError, ~r/summary/i, fn ->
        Gate.evaluate(%{}, %{required: ["branch"]})
      end

      assert_raise ArgumentError, ~r/expected a map|invalid report/i, fn ->
        Gate.evaluate(nil, %{required: ["branch"]})
      end
    end
  end

  describe "LCOV export" do
    test "renders deterministic LCOV validated by an independent parser" do
      report = export_report()
      lcov = Lcov.render(report)

      assert Lcov.render(export_report()) == lcov

      assert lcov ==
               """
               TN:
               SF:lib/demo.ex
               FN:2,function_2_3
               FNDA:5,function_2_3
               FNF:1
               FNH:1
               BRDA:3,7,0,0
               BRDA:3,7,1,1
               BRDA:5,9,0,0
               BRDA:5,9,1,0
               BRF:4
               BRH:1
               DA:3,2
               DA:5,0
               DA:7,1
               LF:3
               LH:2
               end_of_record
               """

      path = tmp_path("demo.lcov")
      File.write!(path, lcov)

      {output, status} =
        System.cmd("python3", [python_script!("validate_lcov.py", lcov_script()), path])

      assert status == 0, "LCOV parser rejected output: #{output}"
      assert output =~ "LCOV_OK branches=4 covered=1"
    end
  end

  describe "Cobertura export" do
    test "renders deterministic XML validated by an external XML parser" do
      report = export_report()
      xml = Cobertura.render(report)

      assert Cobertura.render(export_report()) == xml
      assert xml =~ ~s(<coverage )
      assert xml =~ ~s(timestamp="0")

      path = tmp_path("demo.xml")
      File.write!(path, xml)

      {output, status} =
        System.cmd("python3", [python_script!("validate_cobertura.py", xml_script()), path])

      assert status == 0, "XML parser rejected output: #{output}"
      assert output =~ "XML_OK lines=2/3 branches=1/4"
    end

    test "escapes XML attribute values" do
      file = Report.file("lib/a&b.ex", "source")
      site = Map.put(site("line:1", 1, 1, "line", nil, 1), "file", "lib/a&b.ex")
      xml = Cobertura.render(Report.build([file], [site], [], []))

      assert xml =~ ~s(filename="lib/a&amp;b.ex")

      path = tmp_path("escape.xml")
      File.write!(path, xml)

      script = """
      import sys, xml.etree.ElementTree as ET
      root = ET.parse(sys.argv[1]).getroot()
      assert root.find(".//class").attrib["filename"] == "lib/a&b.ex"
      print("ESCAPE_OK")
      """

      {output, status} = System.cmd("python3", [python_script!("escape_check.py", script), path])
      assert status == 0, output
      assert output =~ "ESCAPE_OK"
    end
  end

  describe "mix hering.gate" do
    test "exits 0 on pass, 3 on gate failure and nonzero for usage errors" do
      source = """
      defmodule HeringGateFixture do
        def run(flag) do
          helper(flag)

          if flag do
            :yes
          else
            :no
          end
        end

        defp helper(value) do
          _ = value
          :ok
        end

        def unused(x) do
          case x do
            1 -> :one
            2 -> :two
          end
        end
      end
      """

      assert {:ok, report} =
               (case Session.start_source(source, "test/fixtures/gate_fixture.ex") do
                  {:ok, session} ->
                    try do
                      result = apply(session.module, :run, ["short_eval"])
                      Session.finish(session, result)
                    after
                      Session.stop(session)
                    end

                  error ->
                    error
                end)

      report_path = tmp_path("report.json")
      :ok = Report.write(report, report_path)

      passing_flags = [
        "--snapshot",
        Report.snapshot_identity(report),
        "--min-line",
        "40",
        "--min-statement",
        "30",
        "--min-function",
        "40",
        "--min-branch",
        "25",
        "--min-condition",
        "30"
      ]

      {output, status} =
        mix_gate(["--report", report_path | passing_flags])

      assert status == 0, output
      assert output =~ "Hering gate PASSED"

      json_out = tmp_path("gate.json")

      {output, status} =
        mix_gate(["--report", report_path, "--json", json_out | passing_flags])

      assert status == 0, output
      decoded = json_out |> File.read!() |> JSON.decode!()
      assert decoded["passed"] == true
      assert decoded["failures"] == []

      failing_flags =
        [
          "--snapshot",
          Report.snapshot_identity(report),
          "--min-line",
          "40",
          "--min-statement",
          "30",
          "--min-function",
          "40",
          "--min-branch",
          "25.001",
          "--min-condition",
          "30"
        ]

      {output, status} = mix_gate(["--report", report_path | failing_flags])
      assert status == 3, output
      assert output =~ "Hering gate FAILED"
      assert output =~ "threshold_not_met"

      {output, status} = mix_gate([])
      assert status == 1
      assert output =~ "usage:"

      {output, status} =
        mix_gate(["--report", tmp_path("missing.json"), "--snapshot", "missing"])

      assert status == 1
      assert output =~ "could not read report"
    end

    test "gate rejects identical report and result paths without deleting the input" do
      assert {:ok, report} = Session.run_fixture("harness/fixtures/decisions.ex", "short_eval")
      report_path = tmp_path("same_report_and_result.json")
      :ok = Report.write(report, report_path)
      original = File.read!(report_path)

      {output, status} =
        mix_gate([
          "--report",
          report_path,
          "--json",
          report_path,
          "--snapshot",
          Report.snapshot_identity(report)
        ])

      assert status == 1, output
      assert File.read(report_path) == {:ok, original}
    end

    test "malformed reports exit 1 without PASSED output or stale JSON result" do
      assert {:ok, report} = Session.run_fixture("harness/fixtures/decisions.ex", "short_eval")

      mutants = [
        Map.delete(report, "sites"),
        Map.put(report, "sites", nil),
        Map.put(report, "sites", %{}),
        Map.put(report, "sites", "not a list"),
        update_in(report, ["summary"], &Map.delete(&1, "branch")),
        put_in(report, ["summary", "branch", "total"], 999),
        put_in(report, ["summary", "branch", "percent"], 99.0),
        Map.delete(report, "unsupported"),
        Map.delete(report, "excluded"),
        Map.delete(report, "schema_version")
      ]

      for {mutant, index} <- Enum.with_index(mutants) do
        report_path = tmp_path("mutant_#{index}.json")
        File.write!(report_path, JSON.encode!(mutant))
        json_out = tmp_path("gate_#{index}.json")
        File.write!(json_out, JSON.encode!(%{"passed" => true}))

        {output, status} =
          mix_gate([
            "--report",
            report_path,
            "--json",
            json_out,
            "--snapshot",
            Report.snapshot_identity(report)
          ])

        assert status == 1, "mutant #{index}: #{output}"
        refute output =~ "Hering gate PASSED"
        refute File.exists?(json_out), "mutant #{index} left a machine-readable gate result"
      end
    end
  end

  defp mix_gate(args) do
    System.cmd("mix", ["hering.gate" | args],
      cd: File.cwd!(),
      env: [{"MIX_ENV", "test"}],
      stderr_to_stdout: true
    )
  end

  defp site(id, line, column, kind, outcome, hits) do
    %{
      "id" => id,
      "file" => "lib/demo.ex",
      "line" => line,
      "column" => column,
      "kind" => kind,
      "outcome" => outcome,
      "hits" => hits
    }
  end

  defp export_report do
    file = Report.file("lib/demo.ex", "defmodule Demo do\nend\n")

    sites = [
      site("function:2:3", 2, 3, "function", nil, 5),
      site("branch:3:7:else", 3, 7, "branch", "else", 0),
      site("branch:3:7:then", 3, 7, "branch", "then", 1),
      site("branch:5:9:evaluated", 5, 9, "branch", "evaluated", 0),
      site("branch:5:9:skipped", 5, 9, "branch", "skipped", 0),
      site("condition:3:7:true", 3, 7, "condition", "true", 1),
      site("condition:3:7:false", 3, 7, "condition", "false", 0),
      site("line:3:5", 3, 5, "line", nil, 2),
      site("line:5:5", 5, 5, "line", nil, 0),
      site("line:7:5", 7, 5, "line", nil, 1),
      site("statement:3:5", 3, 5, "statement", nil, 2)
    ]

    Report.build([file], sites, [], [])
  end

  defp tmp_path(name) do
    dir = Path.join(System.tmp_dir!(), "hering_export_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    Path.join(dir, name)
  end

  defp python_script!(name, content) do
    path = tmp_path(name)
    File.write!(path, content)
    path
  end

  defp lcov_script do
    """
    import sys

    text = open(sys.argv[1], encoding="utf-8").read()
    assert text.endswith("end_of_record\\n"), "missing trailing end_of_record"
    records = text.split("end_of_record\\n")[:-1]
    assert records, "no records"

    total_branches = 0
    total_branch_hits = 0

    for record in records:
        lines = [line for line in record.splitlines() if line]
        assert lines[0] == "TN:", lines[0]
        sf = [line for line in lines if line.startswith("SF:")]
        assert len(sf) == 1, sf
        assert sf[0] != "SF:", "empty source file"

        fn = [line for line in lines if line.startswith("FN:")]
        fnda = [line for line in lines if line.startswith("FNDA:")]
        brda = [line for line in lines if line.startswith("BRDA:")]
        da = [line for line in lines if line.startswith("DA:")]

        counts = {}
        for line in lines:
            if ":" in line:
                key, value = line.split(":", 1)
                if key in ("FNF", "FNH", "BRF", "BRH", "LF", "LH"):
                    assert key not in counts
                    counts[key] = int(value)

        assert len(fn) == len(fnda) == counts["FNF"]
        assert counts["FNH"] == sum(1 for l in fnda if int(l.split(":", 1)[1].split(",")[0]) > 0)

        assert counts["BRF"] == len(brda), (counts["BRF"], len(brda))
        seen = set()
        branch_hits = 0
        for line in brda:
            parts = line.split(":", 1)[1].split(",")
            assert len(parts) == 4, line
            ln, block, branch = int(parts[0]), int(parts[1]), int(parts[2])
            assert ln > 0 and block > 0 and branch >= 0, line
            assert (ln, block, branch) not in seen, "duplicate BRDA id"
            seen.add((ln, block, branch))
            taken = parts[3]
            if taken != "-":
                value = int(taken)
                assert value >= 0
                if value > 0:
                    branch_hits += 1
        assert counts["BRH"] == branch_hits, (counts["BRH"], branch_hits)

        da_lines = set()
        for line in da:
            number, hits = line.split(":", 1)[1].split(",")
            number, hits = int(number), int(hits)
            assert number > 0 and hits >= 0
            assert number not in da_lines
            da_lines.add(number)
        assert counts["LF"] == len(da)
        assert counts["LH"] == sum(1 for l in da if int(l.split(":", 1)[1].split(",")[1]) > 0)

        total_branches += counts["BRF"]
        total_branch_hits += counts["BRH"]

    print(f"LCOV_OK branches={total_branches} covered={total_branch_hits}")
    """
  end

  defp xml_script do
    """
    import re
    import sys
    import xml.etree.ElementTree as ET

    root = ET.parse(sys.argv[1]).getroot()
    assert root.tag == "coverage"

    attrs = root.attrib
    lines_valid = int(attrs["lines-valid"])
    lines_covered = int(attrs["lines-covered"])
    branches_valid = int(attrs["branches-valid"])
    branches_covered = int(attrs["branches-covered"])

    all_lines = root.findall(".//class/lines/line")
    assert len(all_lines) == lines_valid, (len(all_lines), lines_valid)
    assert sum(1 for l in all_lines if int(l.attrib["hits"]) > 0) == lines_covered

    conditions = []
    for line in all_lines:
        if line.attrib.get("branch") == "true":
            match = re.match(r"^(\\d+)% \\((\\d+)/(\\d+)\\)$", line.attrib["condition-coverage"])
            assert match, line.attrib["condition-coverage"]
            conditions_here = line.findall("./conditions/condition")
            total = int(match.group(3))
            covered = int(match.group(2))
            assert len(conditions_here) == total, (len(conditions_here), total)
            assert sum(1 for c in conditions_here if c.attrib["coverage"] == "100%") == covered
            conditions.extend(conditions_here)
        else:
            assert line.find("conditions") is None

    assert len(conditions) == branches_valid, (len(conditions), branches_valid)
    assert sum(1 for c in conditions if c.attrib["coverage"] == "100%") == branches_covered

    def rate(covered, total):
        return 0.0 if total == 0 else covered / total

    assert abs(float(attrs["line-rate"]) - rate(lines_covered, lines_valid)) < 1e-9
    assert abs(float(attrs["branch-rate"]) - rate(branches_covered, branches_valid)) < 1e-9

    for cls in root.findall(".//class"):
        class_lines = cls.findall("./lines/line")
        class_total = len(class_lines)
        class_covered = sum(1 for l in class_lines if int(l.attrib["hits"]) > 0)
        assert abs(float(cls.attrib["line-rate"]) - rate(class_covered, class_total)) < 1e-9
        class_conditions = [
            c for l in class_lines for c in l.findall("./conditions/condition")
        ]
        class_branch_total = len(class_conditions)
        class_branch_covered = sum(
            1 for c in class_conditions if c.attrib["coverage"] == "100%"
        )
        assert abs(
            float(cls.attrib["branch-rate"]) - rate(class_branch_covered, class_branch_total)
        ) < 1e-9

    print(f"XML_OK lines={lines_covered}/{lines_valid} branches={branches_covered}/{branches_valid}")
    """
  end

  describe "explicit completeness evidence" do
    test "strict gate rejects unknown completeness even at 100 percent" do
      full =
        report(%{
          "line" => {10, 10},
          "statement" => {10, 10},
          "function" => {5, 5},
          "branch" => {4, 4},
          "condition" => {4, 4}
        })

      unknown =
        Map.put(
          full,
          "completeness",
          Map.new(~w(line statement function branch condition), &{&1, "unknown"})
        )

      policy = %{
        thresholds: %{
          "line" => 95,
          "statement" => 95,
          "function" => 95,
          "branch" => 95,
          "condition" => 95
        },
        required: ~w(line statement function branch condition)
      }

      assert {:error, result} = Gate.evaluate(unknown, policy)
      refute result["passed"]
      assert result["completeness"] == unknown["completeness"]
      assert Enum.all?(Map.values(result["metrics"]), &(&1["percent"] == 100.0))
      assert length(result["failures"]) == 5
      assert Enum.all?(result["failures"], &(&1["reason"] == "unknown_completeness"))

      assert Enum.all?(result["metrics"], fn {_metric, entry} ->
               entry["completeness"] == "unknown"
             end)
    end

    test "incomplete completeness fails required and strict gate without unsupported entries" do
      full =
        report(%{
          "line" => {1, 1},
          "statement" => {1, 1},
          "function" => {1, 1},
          "branch" => {1, 1},
          "condition" => {1, 1}
        })

      incomplete =
        Map.put(full, "completeness", Map.put(full["completeness"], "line", "incomplete"))

      assert {:error, result} = Gate.evaluate(incomplete, %{required: ["line"]})

      assert [%{"metric" => "line", "reason" => "incomplete_metric"}] =
               Enum.filter(result["failures"], &(&1["metric"] == "line"))

      assert {:error, strict_result} = Gate.evaluate(incomplete, %{thresholds: %{"branch" => 50}})

      assert Enum.any?(
               strict_result["failures"],
               &(&1["metric"] == "line" and &1["reason"] == "incomplete_metric")
             )

      assert {:ok, _} =
               Gate.evaluate(incomplete, %{
                 thresholds: %{"branch" => 50},
                 strict_unsupported: false
               })
    end

    test "mix hering.gate exits 3 for unknown completeness even at 100 percent" do
      unknown =
        report(%{"branch" => {1, 1}})
        |> Map.put(
          "completeness",
          Map.new(~w(line statement function branch condition), &{&1, "unknown"})
        )

      path = tmp_path("unknown.json")
      :ok = Report.write(unknown, path)

      {output, status} =
        mix_gate([
          "--report",
          path,
          "--min-branch",
          "95",
          "--snapshot",
          Report.snapshot_identity(unknown)
        ])

      assert status == 3, output
      assert output =~ "Hering gate FAILED"
      assert output =~ "unknown_completeness"
      refute output =~ "Hering gate PASSED"
    end

    test "malformed, missing or contradicted completeness is rejected before policy" do
      base = report(%{"branch" => {1, 1}})

      mutants = [
        fn r -> Map.delete(r, "completeness") end,
        fn r -> Map.put(r, "completeness", nil) end,
        fn r -> Map.put(r, "completeness", []) end,
        fn r -> Map.update!(r, "completeness", &Map.delete(&1, "line")) end,
        fn r -> Map.update!(r, "completeness", &Map.put(&1, "mcdc", "complete")) end,
        fn r -> Map.update!(r, "completeness", &Map.put(&1, "branch", "maybe")) end,
        fn _r ->
          report(%{"branch" => {1, 1}}, [unsupported_entry("branch")])
          |> Map.update!("completeness", &Map.put(&1, "branch", "complete"))
        end
      ]

      for mutate <- mutants do
        assert_raise ArgumentError, fn ->
          Gate.evaluate(mutate.(base), %{thresholds: %{"branch" => 95}, strict_unsupported: false})
        end
      end
    end
  end

  describe "provenance and freshness verification" do
    @fresh_source "defmodule Demo do\n  def run, do: :ok\nend\n"
    @complete Map.new(~w(line statement function branch condition), &{&1, "complete"})

    test "fresh report verifies against source root and explicit snapshot identity" do
      {root, report} = fresh_fixture("files")

      assert Report.verify_sources(report, root) == :ok
      assert Report.verify_snapshot(report, Report.snapshot_identity(report)) == :ok
      assert Report.validate!(report) == report

      policy = %{
        thresholds: %{"branch" => 95},
        required: ["branch"],
        source_root: root,
        allow_zero_denominator: true,
        strict_unsupported: false
      }

      assert {:ok, result} = Gate.evaluate(report, policy)
      assert result["provenance"]["verified"] == true

      assert {:ok, snap_result} =
               Gate.evaluate(report, %{
                 thresholds: %{"branch" => 95},
                 required: ["branch"],
                 snapshot: Report.snapshot_identity(report),
                 allow_zero_denominator: true,
                 strict_unsupported: false
               })

      assert snap_result["passed"] == true
    end

    test "modified, added, removed and different-target sources fail closed" do
      {root, report} = fresh_fixture("roots")

      File.write!(
        Path.join(root, "lib/demo.ex"),
        "defmodule Demo do\n  def run, do: :changed\nend\n"
      )

      assert {:error, {:source_hash_mismatch, "lib/demo.ex", _, _}} =
               Report.verify_sources(report, root)

      File.write!(Path.join(root, "lib/demo.ex"), @fresh_source)
      File.write!(Path.join(root, "lib/extra.ex"), "defmodule Extra do\nend\n")

      assert {:error, {:extra_source, "lib/extra.ex"}} = Report.verify_sources(report, root)

      File.rm!(Path.join(root, "lib/extra.ex"))
      File.rm!(Path.join(root, "lib/demo.ex"))

      assert {:error, {:missing_source, "lib/demo.ex"}} = Report.verify_sources(report, root)

      {other_root, _} = fresh_fixture("roots")

      File.write!(
        Path.join(other_root, "lib/demo.ex"),
        "defmodule Demo do\n  def run, do: :other\nend\n"
      )

      assert {:error, {:source_hash_mismatch, "lib/demo.ex", _, _}} =
               Report.verify_sources(report, other_root)

      assert {:error, result} =
               Gate.evaluate(report, %{
                 thresholds: %{},
                 required: [],
                 source_root: other_root,
                 strict_unsupported: false
               })

      assert Enum.any?(result["failures"], &(&1["metric"] == "provenance"))
      assert result["provenance"]["verified"] == false
    end

    test "unverifiable report, wrong config and symlink sources fail closed" do
      {root, report} = fresh_fixture("files")
      no_provenance = Map.delete(report, "provenance")

      assert {:error, :missing_provenance} = Report.verify_sources(no_provenance, root)
      assert {:error, :missing_provenance} = Report.verify_snapshot(no_provenance, "x")

      assert {:error, result} =
               Gate.evaluate(report, %{
                 thresholds: %{},
                 required: [],
                 require_freshness: true,
                 strict_unsupported: false
               })

      assert result["failures"] |> Enum.any?(&(&1["reason"] == "missing_freshness_evidence"))

      wrong_config =
        Report.put_provenance(
          Map.delete(report, "provenance"),
          %{"mode" => "files", "files" => ["lib/demo.ex"]},
          instrumentation: Map.put(Report.instrumentation_identity(), "version", "999")
        )

      assert {:error, {:instrumentation_mismatch, _}} = Report.verify_sources(wrong_config, root)

      outside =
        Path.join(System.tmp_dir!(), "hering_outside_#{System.unique_integer([:positive])}.ex")

      File.write!(outside, "defmodule Outside do\nend\n")
      on_exit(fn -> File.rm(outside) end)
      File.ln_s!(outside, Path.join(root, "lib/link.ex"))
      roots_report = fresh_fixture("roots") |> elem(1)

      assert {:error, {:symlink_source, "lib/link.ex"}} =
               Report.verify_sources(roots_report, root)

      link_root =
        Path.join(System.tmp_dir!(), "hering_rootlink_#{System.unique_integer([:positive])}")

      File.ln_s!(root, link_root)
      on_exit(fn -> File.rm(link_root) end)

      assert {:error, {:invalid_root, :symlink}} = Report.verify_sources(report, link_root)

      assert {:error, {:invalid_root, :not_a_directory}} =
               Report.verify_sources(report, Path.join(root, "lib/demo.ex"))

      assert {:error, {:invalid_root, :enoent}} =
               Report.verify_sources(report, Path.join(root, "missing"))
    end

    test "cli verifies stale reports with exit 3 and requires source evidence" do
      {root, report} = fresh_fixture("files")
      path = tmp_path("fresh_report.json")
      :ok = Report.write(report, path)

      flags = [
        "--min-line",
        "0",
        "--min-statement",
        "0",
        "--min-function",
        "0",
        "--min-branch",
        "0",
        "--min-condition",
        "0",
        "--allow-zero"
      ]

      {output, status} = mix_gate(["--report", path, "--source-root", root | flags])
      assert status == 0, output
      assert output =~ "Hering gate PASSED"

      File.write!(
        Path.join(root, "lib/demo.ex"),
        "defmodule Demo do\n  def run, do: :stale\nend\n"
      )

      {stale_output, stale_status} = mix_gate(["--report", path, "--source-root", root | flags])
      assert stale_status == 3, stale_output
      assert stale_output =~ "Hering gate FAILED"
      assert stale_output =~ "source_hash_mismatch" or stale_output =~ "provenance"

      {usage_output, usage_status} = mix_gate(["--report", path | flags])
      assert usage_status == 1
      assert usage_output =~ "usage:"
    end
  end

  describe "build freshness gate" do
    test "opt-in strict build freshness passes matching evidence and stays off by default" do
      report = build_gate_report()
      base_policy = build_gate_policy()

      assert {:ok, default_result} = Gate.evaluate(report, base_policy)
      assert default_result["passed"] == true

      legacy = Map.delete(report, "build")
      assert {:ok, legacy_result} = Gate.evaluate(legacy, base_policy)
      assert legacy_result["passed"] == true

      strict_policy = Map.put(base_policy, :require_build_freshness, true)
      assert {:ok, result} = Gate.evaluate(report, strict_policy)
      assert result["passed"] == true
      assert result["provenance"]["verified"] == true
    end

    test "strict build freshness fails closed for missing, unavailable and mismatched evidence" do
      base_policy = Map.put(build_gate_policy(), :require_build_freshness, true)
      report = build_gate_report()

      missing = Map.delete(report, "build")

      assert {:error, missing_result} = Gate.evaluate(missing, base_policy)
      assert missing_result["passed"] == false
      assert missing_result["provenance"]["verified"] == false

      assert Enum.any?(missing_result["failures"], fn failure ->
               failure["metric"] == "provenance" and failure["reason"] == "build_missing"
             end)

      unavailable =
        build_gate_report(
          compile_config: %{"status" => "unavailable", "reason" => "not_a_mix_project"}
        )

      assert {:error, unavailable_result} = Gate.evaluate(unavailable, base_policy)

      assert Enum.any?(unavailable_result["failures"], fn failure ->
               failure["metric"] == "provenance" and failure["reason"] == "build_unavailable" and
                 failure["detail"] =~ "compile_config"
             end)

      runtime_changed = build_gate_report(runtime_elixir: "0.0.0-test")
      assert {:error, mismatch_result} = Gate.evaluate(runtime_changed, base_policy)

      assert Enum.any?(mismatch_result["failures"], fn failure ->
               failure["metric"] == "provenance" and failure["reason"] == "build_mismatch" and
                 failure["detail"] =~ "runtime"
             end)
    end

    test "strict build freshness requires source_root and boolean policy" do
      report = build_gate_report()

      assert_raise ArgumentError, ~r/require_build_freshness requires source_root/, fn ->
        Gate.evaluate(report, %{thresholds: %{}, required: [], require_build_freshness: true})
      end

      assert_raise ArgumentError, ~r/invalid require_build_freshness/, fn ->
        Gate.evaluate(
          report,
          Map.put(build_gate_policy(), :require_build_freshness, "yes")
        )
      end
    end

    test "cli strict build freshness passes matching report and rejects missing/usage" do
      report = build_gate_report()
      report_path = tmp_path("build_fresh_report.json")
      :ok = Report.write(report, report_path)

      flags = [
        "--report",
        report_path,
        "--source-root",
        File.cwd!(),
        "--require-build-freshness",
        "--min-line",
        "0",
        "--min-statement",
        "0",
        "--min-function",
        "0",
        "--min-branch",
        "0",
        "--min-condition",
        "0",
        "--allow-zero",
        "--no-strict-unsupported"
      ]

      {output, status} = mix_gate(flags)
      assert status == 0, output
      assert output =~ "Hering gate PASSED"

      missing = Map.delete(report, "build")
      missing_path = tmp_path("build_missing_report.json")
      :ok = Report.write(missing, missing_path)

      missing_flags =
        Enum.map(flags, fn
          ^report_path -> missing_path
          other -> other
        end)

      {missing_output, missing_status} = mix_gate(missing_flags)
      assert missing_status == 3, missing_output
      assert missing_output =~ "Hering gate FAILED"
      assert missing_output =~ "build_missing"

      {usage_output, usage_status} =
        mix_gate([
          "--report",
          report_path,
          "--snapshot",
          Report.snapshot_identity(report),
          "--require-build-freshness"
        ])

      assert usage_status == 1
      assert usage_output =~ "usage:"
    end
  end

  defp build_gate_policy do
    %{
      thresholds: %{},
      required: [],
      strict_unsupported: false,
      allow_zero_denominator: false,
      source_root: File.cwd!()
    }
  end

  defp build_gate_report(opts \\ []) do
    source = File.read!(Path.join(File.cwd!(), @build_source_file))
    config = Mix.Project.config()

    base_build =
      Report.build_identity(project_root: File.cwd!(), mix_config: config)

    build =
      case Keyword.get(opts, :compile_config) do
        nil ->
          runtime =
            case Keyword.get(opts, :runtime_elixir) do
              nil -> nil
              value -> Map.put(base_build["context"]["runtime"], "elixir", value)
            end

          Report.build_identity(
            project_root: File.cwd!(),
            mix_config: config,
            runtime: runtime
          )

        compile_config ->
          Report.build_identity(
            project_root: File.cwd!(),
            mix_config: config,
            compile_config: compile_config
          )
      end

    Report.build(
      [Report.file(@build_source_file, source)],
      [],
      [],
      [],
      Map.new(~w(line statement function branch condition), &{&1, "complete"})
    )
    |> Report.put_provenance(%{"mode" => "files", "files" => [@build_source_file]})
    |> Report.put_build(build)
  end

  defp fresh_fixture(mode) do
    root =
      Path.join(System.tmp_dir!(), "hering_fresh_#{System.unique_integer([:positive])}")

    File.mkdir_p!(Path.join(root, "lib"))
    File.write!(Path.join(root, "lib/demo.ex"), @fresh_source)
    on_exit(fn -> File.rm_rf!(root) end)
    files = [Report.file("lib/demo.ex", @fresh_source)]

    scope =
      case mode do
        "files" -> %{"mode" => "files", "files" => ["lib/demo.ex"]}
        "roots" -> %{"mode" => "roots", "roots" => ["lib"]}
      end

    report =
      Report.build(files, [], [], [], @complete)
      |> Report.put_provenance(scope)

    {root, report}
  end
end
