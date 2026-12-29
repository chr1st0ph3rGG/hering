defmodule Hering.AgentIntegrationTest do
  use ExUnit.Case, async: false

  @moduletag timeout: 120_000

  alias Hering.{Diagnostics, Gate, Report, Session}

  defp fixture_report(scenario) do
    assert {:ok, report} = Session.run_fixture("harness/fixtures/decisions.ex", scenario)
    report
  end

  defp tmp_path(name) do
    dir = Path.join(System.tmp_dir!(), "hering_agent_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    Path.join(dir, name)
  end

  defp mix_gate(args) do
    System.cmd("mix", ["hering.gate" | args],
      cd: File.cwd!(),
      env: [{"MIX_ENV", "test"}],
      stderr_to_stdout: true
    )
  end

  defp uncovered_for(report, kind, outcome) do
    report
    |> Diagnostics.uncovered()
    |> Enum.filter(&(&1["kind"] == kind and &1["outcome"] == outcome))
    |> Enum.map(&{&1["line"], &1["column"], &1["outcome"]})
  end

  describe "uncovered evidence" do
    test "records file, source span, decision/outcome and count for every zero-hit site" do
      report = fixture_report("then")
      uncovered = Diagnostics.uncovered(report)

      assert length(uncovered) == 22

      for record <- uncovered do
        assert is_binary(record["id"])
        assert record["file"] == "harness/fixtures/decisions.ex"
        assert is_integer(record["line"]) and record["line"] > 0
        assert is_integer(record["column"]) and record["column"] > 0
        assert record["kind"] in ~w(line statement function branch condition)
        assert record["decision"] == record["kind"]
        assert record["hits"] == 0
        assert record["count"] == 0
      end

      assert %{
               "line" => 8,
               "column" => 5,
               "decision" => "branch",
               "outcome" => "else",
               "count" => 0
             } =
               Enum.find(uncovered, fn record ->
                 record["kind"] == "branch" and record["line"] == 8 and
                   record["outcome"] == "else"
               end)

      assert Enum.any?(uncovered, fn record ->
               record["kind"] == "condition" and record["line"] == 12 and
                 record["column"] == 5 and record["outcome"] == "false"
             end)

      assert Enum.any?(uncovered, fn record ->
               record["kind"] == "function" and record["line"] == 15
             end)

      keys =
        Enum.map(uncovered, fn record ->
          {record["file"], record["line"], record["column"], record["kind"],
           record["outcome"] || "", record["id"]}
        end)

      assert keys == Enum.sort(keys)

      no_sites = %{"schema_version" => 1, "sites" => "garbage"}

      assert_raise ArgumentError, ~r/sites must be a list/i, fn ->
        Diagnostics.uncovered(no_sites)
      end
    end

    test "uncovered JSON and gate results are deterministic over 10 repeated runs" do
      report = fixture_report("short_eval")
      expected_json = Diagnostics.uncovered_json(report)
      assert String.ends_with?(expected_json, "\n")
      assert expected_json |> JSON.decode!() == Diagnostics.uncovered(report)

      for _ <- 1..10 do
        assert Diagnostics.uncovered_json(report) == expected_json
        assert Diagnostics.uncovered(report) == Diagnostics.uncovered(report)
      end

      policy = %{thresholds: %{"branch" => 95}, required: ["branch"]}

      gate_result = Diagnostics.json(Gate.evaluate(report, policy) |> elem(1))

      assert Enum.all?(1..10, fn _ ->
               Gate.evaluate(report, policy) |> elem(1) |> Diagnostics.json() == gate_result
             end)

      assert Enum.all?(1..10, fn _ ->
               Diagnostics.json(Diagnostics.uncovered(report)) == expected_json
             end)
    end
  end

  describe "machine-readable gate results and exit codes" do
    test "pass, gate failure and usage/infrastructure errors have distinct exit codes" do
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

      pass_json = tmp_path("pass.json")

      {output, status} =
        mix_gate(["--report", report_path, "--json", pass_json | passing_flags])

      assert status == 0, output
      assert output =~ "Hering gate PASSED"
      pass_result = pass_json |> File.read!() |> JSON.decode!()
      assert pass_result["passed"] == true
      assert pass_result["failures"] == []

      assert Map.keys(pass_result["metrics"]) |> Enum.sort() ==
               ~w(branch condition function line statement)

      fail_json = tmp_path("fail.json")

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

      {output, status} =
        mix_gate(["--report", report_path, "--json", fail_json | failing_flags])

      assert status == 3, output
      assert output =~ "Hering gate FAILED"
      fail_result = fail_json |> File.read!() |> JSON.decode!()
      assert fail_result["passed"] == false

      assert fail_result["failures"] == [
               %{
                 "metric" => "branch",
                 "reason" => "threshold_not_met",
                 "covered" => 1,
                 "total" => 4,
                 "threshold" => "25.001"
               }
             ]

      {output, usage_status} = mix_gate([])
      assert usage_status not in [0, 3]
      assert output =~ "usage:"

      {output, missing_status} =
        mix_gate(["--report", tmp_path("missing.json"), "--snapshot", "missing"])

      assert missing_status not in [0, 3]
      assert output =~ "could not read report"

      bad_json = tmp_path("bad.json")
      File.write!(bad_json, "{not json")
      {_output, bad_json_status} = mix_gate(["--report", bad_json, "--snapshot", "missing"])
      assert bad_json_status not in [0, 3]
    end
  end

  describe "seeded mutants" do
    test "wrong-denominator mutant is rejected by report consistency checks" do
      report = fixture_report("then")
      policy = %{thresholds: %{"branch" => 10}, required: ["branch"], strict_unsupported: false}
      assert {:ok, _} = Gate.evaluate(report, policy)

      wrong_denominator =
        put_in(report, ["summary", "branch", "total"], 2)

      assert_raise ArgumentError, ~r/inconsistent with sites/i, fn ->
        Gate.evaluate(wrong_denominator, policy)
      end

      wrong_percent = put_in(report, ["summary", "branch", "percent"], 12.3)

      assert_raise ArgumentError, ~r/inconsistent with sites/i, fn ->
        Gate.evaluate(wrong_percent, policy)
      end

      # Evidence comes from the site inventory, so it is not fooled by a
      # fabricated summary denominator.
      assert length(Diagnostics.uncovered(wrong_denominator)) == 22

      mutant_path = tmp_path("wrong_denominator.json")
      File.write!(mutant_path, JSON.encode!(wrong_denominator))

      {output, status} =
        mix_gate([
          "--report",
          mutant_path,
          "--snapshot",
          Report.snapshot_identity(report),
          "--min-line",
          "10",
          "--min-statement",
          "10",
          "--min-function",
          "10",
          "--min-branch",
          "10",
          "--min-condition",
          "10"
        ])

      assert status not in [0, 3], output
      assert output =~ "inconsistent with sites"
    end

    test "missing or malformed inventory fails closed even with lenient policies" do
      report = fixture_report("then")

      lenient = %{
        thresholds: %{"branch" => 10},
        required: ["branch"],
        strict_unsupported: false,
        allow_zero_denominator: true
      }

      assert {:ok, _} = Gate.evaluate(report, lenient)

      mutations = [
        fn r -> Map.delete(r, "sites") end,
        fn r -> Map.put(r, "sites", nil) end,
        fn r -> Map.put(r, "sites", %{}) end,
        fn r -> Map.put(r, "sites", "not a list") end,
        fn r -> Map.delete(r, "unsupported") end,
        fn r -> Map.delete(r, "excluded") end,
        fn r -> Map.update!(r, "summary", &Map.delete(&1, "branch")) end
      ]

      for mutate <- mutations do
        mutant = mutate.(report)
        assert_raise ArgumentError, fn -> Gate.evaluate(mutant, lenient) end
      end
    end

    test "swapped-branch mutant is killed by outcome-specific uncovered evidence" do
      report = fixture_report("else")
      original_outcomes = uncovered_for(report, "branch", "then")

      assert {8, 5, "then"} in original_outcomes

      refute Enum.any?(original_outcomes, fn {line, _col, outcome} ->
               line == 8 and outcome == "else"
             end)

      swapped =
        update_in(report, ["sites"], fn sites ->
          Enum.map(sites, fn site ->
            if site["kind"] == "branch" and site["line"] == 8 do
              Map.put(site, "hits", if(site["outcome"] == "then", do: 1, else: 0))
            else
              site
            end
          end)
        end)

      # Hit totals and percentages are identical; only the outcome mapping
      # changed, so summary-only checks cannot see the mutant.
      assert swapped["summary"] == report["summary"]

      mutant_outcomes = uncovered_for(swapped, "branch", "else")
      assert {8, 5, "else"} in mutant_outcomes

      refute uncovered_for(swapped, "branch", "then") == original_outcomes

      # A gate over branch threshold does not distinguish the two reports,
      # but the outcome-level evidence does: this is the seed the acceptance
      # table in harness/fixtures/decisions.json kills.
      policy = %{
        thresholds: %{"branch" => 80},
        required: ["branch"],
        strict_unsupported: false
      }

      assert {:error, original_result} = Gate.evaluate(report, policy)
      assert {:error, mutant_result} = Gate.evaluate(swapped, policy)
      assert original_result["metrics"]["branch"] == mutant_result["metrics"]["branch"]

      assert Diagnostics.uncovered(report) != Diagnostics.uncovered(swapped)
    end
  end
end
