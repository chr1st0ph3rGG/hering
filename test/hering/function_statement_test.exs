defmodule Hering.FunctionStatementTest do
  use ExUnit.Case, async: false

  alias Hering.{Instrumenter, Session}

  @fixture "harness/fixtures/decisions.ex"
  @fixture_source File.read!(@fixture)

  # Independently authored from harness/fixtures/decisions.ex:
  #   line 2-5: four run/1 clauses, def at column 3, body call at column 24/24/30/30
  #   line 7/8: choose/1, body if at column 5; branch literals "yes" at 18, "no" at 31
  #   line 11/12: both/1, body `and` at column 5
  #   line 15: rhs/0, body true at column 17
  @expected_sites [
    {"branch", 8, 5, "else"},
    {"branch", 8, 5, "then"},
    {"branch", 12, 10, "evaluated"},
    {"branch", 12, 10, "skipped"},
    {"condition", 8, 8, "false"},
    {"condition", 8, 8, "true"},
    {"condition", 12, 5, "false"},
    {"condition", 12, 5, "true"},
    {"condition", 12, 14, "false"},
    {"condition", 12, 14, "true"},
    {"function", 2, 3, nil},
    {"function", 3, 3, nil},
    {"function", 4, 3, nil},
    {"function", 5, 3, nil},
    {"function", 7, 3, nil},
    {"function", 11, 3, nil},
    {"function", 15, 3, nil},
    {"line", 2, 24, nil},
    {"line", 3, 24, nil},
    {"line", 4, 30, nil},
    {"line", 5, 30, nil},
    {"line", 8, 5, nil},
    {"line", 12, 5, nil},
    {"line", 15, 17, nil},
    {"statement", 2, 24, nil},
    {"statement", 3, 24, nil},
    {"statement", 4, 30, nil},
    {"statement", 5, 30, nil},
    {"statement", 8, 5, nil},
    {"statement", 8, 18, nil},
    {"statement", 8, 31, nil},
    {"statement", 12, 5, nil},
    {"statement", 15, 17, nil}
  ]

  defp table(report) do
    Enum.map(report["sites"], fn s ->
      {s["kind"], s["line"], s["column"], s["outcome"]}
    end)
  end

  defp hits(report) do
    Map.new(report["sites"], fn s ->
      {{s["kind"], s["line"], s["column"], s["outcome"]}, s["hits"]}
    end)
  end

  defp hit_set(report, kind) do
    report["sites"]
    |> Enum.filter(&(&1["kind"] == kind and &1["hits"] > 0))
    |> Enum.map(fn s -> {s["line"], s["column"], s["outcome"]} end)
    |> Enum.sort()
  end

  test "inventory exposes a hand-authored deterministic site table for the fixture" do
    assert {:ok, inventory} = Instrumenter.inventory(@fixture_source, @fixture)
    assert Enum.sort(table(inventory)) == Enum.sort(@expected_sites)
    assert length(table(inventory)) == 33
    assert Enum.all?(inventory["sites"], &(&1["hits"] == 0))

    ids = Enum.map(inventory["sites"], & &1["id"])
    assert Enum.all?(ids, &is_binary/1)
    assert length(Enum.uniq(ids)) == length(ids)

    assert inventory["unsupported"] == []

    assert {:ok, again} = Instrumenter.inventory(@fixture_source, @fixture)
    assert again == inventory
  end

  test "line sites are derived from statement sites only" do
    assert {:ok, inventory} = Instrumenter.inventory(@fixture_source, @fixture)

    statements =
      inventory["sites"]
      |> Enum.filter(&(&1["kind"] == "statement"))
      |> Enum.group_by(& &1["line"])

    line_sites = Enum.filter(inventory["sites"], &(&1["kind"] == "line"))

    assert Enum.sort(Enum.map(line_sites, & &1["line"])) ==
             Enum.sort(Map.keys(statements))

    for line_site <- line_sites do
      expected_column =
        statements[line_site["line"]]
        |> Enum.map(& &1["column"])
        |> Enum.min()

      assert line_site["column"] == expected_column
      assert line_site["outcome"] == nil
    end

    # Lines 7 and 11 only declare functions; they must not become line sites.
    refute Enum.any?(line_sites, &(&1["line"] in [7, 11]))
  end

  test "fixture scenarios record exact function, statement and line hits" do
    cases = [
      {"then", "yes", [{2, 3, nil}, {7, 3, nil}], [{2, 24, nil}, {8, 5, nil}, {8, 18, nil}],
       %{2 => 1, 8 => 2}},
      {"else", "no", [{3, 3, nil}, {7, 3, nil}], [{3, 24, nil}, {8, 5, nil}, {8, 31, nil}],
       %{3 => 1, 8 => 2}},
      {"short_skip", false, [{4, 3, nil}, {11, 3, nil}], [{4, 30, nil}, {12, 5, nil}],
       %{4 => 1, 12 => 1}},
      {"short_eval", true, [{5, 3, nil}, {11, 3, nil}, {15, 3, nil}],
       [{5, 30, nil}, {12, 5, nil}, {15, 17, nil}], %{5 => 1, 12 => 1, 15 => 1}}
    ]

    for {scenario, expected_result, expected_functions, expected_statements, expected_lines} <-
          cases do
      assert {:ok, report} = Session.run_fixture(@fixture, scenario)
      assert report["result"] === expected_result
      assert Enum.sort(table(report)) == Enum.sort(@expected_sites)

      assert hit_set(report, "function") == Enum.sort(expected_functions)
      assert hit_set(report, "statement") == Enum.sort(expected_statements)

      actual_lines =
        report["sites"]
        |> Enum.filter(&(&1["kind"] == "line" and &1["hits"] > 0))
        |> Map.new(&{&1["line"], &1["hits"]})

      assert actual_lines == expected_lines

      summary = report["summary"]
      assert summary["function"]["total"] == 7
      assert summary["statement"]["total"] == 9
      assert summary["line"]["total"] == 7
      assert summary["branch"]["total"] == 4
      assert summary["condition"]["total"] == 6

      expected_condition_covered =
        %{"then" => 1, "else" => 1, "short_skip" => 1, "short_eval" => 2}[scenario]

      assert summary["condition"]["covered"] == expected_condition_covered

      for kind <- ~w(function statement line) do
        covered = Enum.count(report["sites"], &(&1["kind"] == kind and &1["hits"] > 0))
        assert summary[kind]["covered"] == covered
      end
    end
  end

  test "never-entered functions and their bodies stay at zero" do
    source = """
    defmodule HeringTestFixtures.Untouched do
      def used do
        :used
      end

      def untouched do
        send(self(), :never)
        :untouched
      end
    end
    """

    {:ok, session} = Session.start_source(source, "test/fixtures/untouched.ex")

    assert apply(session.module, :used, []) === :used
    refute_received :never

    assert {:ok, report} = Session.finish(session, :manual)
    index = hits(report)

    assert index[{"function", 2, 3, nil}] == 1
    assert index[{"function", 6, 3, nil}] == 0
    assert index[{"statement", 3, 5, nil}] == 1
    assert index[{"statement", 7, 5, nil}] == 0
    assert index[{"statement", 8, 5, nil}] == 0
    assert index[{"line", 3, 5, nil}] == 1
    assert index[{"line", 7, 5, nil}] == 0
    assert index[{"line", 8, 5, nil}] == 0
  end

  test "sequential statements are counted on entry even when a later one raises" do
    source = """
    defmodule HeringTestFixtures.RaisesInBody do
      def run do
        send(self(), :first)
        raise "boom"
        send(self(), :never)
      end
    end
    """

    {:ok, session} = Session.start_source(source, "test/fixtures/raises.ex")

    assert_raise RuntimeError, "boom", fn ->
      apply(session.module, :run, [])
    end

    assert_received :first
    refute_received :never

    assert {:ok, report} = Session.finish(session, :manual)
    index = hits(report)

    assert index[{"function", 2, 3, nil}] == 1
    assert index[{"statement", 3, 5, nil}] == 1
    assert index[{"statement", 4, 5, nil}] == 1
    assert index[{"statement", 5, 5, nil}] == 0
    assert index[{"line", 3, 5, nil}] == 1
    assert index[{"line", 4, 5, nil}] == 1
    assert index[{"line", 5, 5, nil}] == 0
  end

  test "two statements on the same line are distinct sites" do
    source = """
    defmodule HeringTestFixtures.SameLine do
      def run, do: (send(self(), :a); send(self(), :b))
    end
    """

    {:ok, inventory} = Instrumenter.inventory(source, "test/fixtures/same_line.ex")

    statements =
      inventory["sites"]
      |> Enum.filter(&(&1["kind"] == "statement"))
      |> Enum.sort_by(& &1["column"])

    assert [{2, 17}, {2, 35}] == Enum.map(statements, &{&1["line"], &1["column"]})
    assert statements |> Enum.map(& &1["id"]) |> Enum.uniq() |> length() == 2

    {:ok, session} = Session.start_source(source, "test/fixtures/same_line.ex")
    assert apply(session.module, :run, []) === :b
    assert_received :a
    assert_received :b

    assert {:ok, report} = Session.finish(session, :manual)
    index = hits(report)
    assert index[{"statement", 2, 17, nil}] == 1
    assert index[{"statement", 2, 35, nil}] == 1
    assert index[{"line", 2, 17, nil}] == 2
    assert index[{"function", 2, 3, nil}] == 1
  end

  test "inventory returns errors for invalid source" do
    assert {:error, {:parse_error, _, _, _}} =
             Instrumenter.inventory("defmodule M do", "test/fixtures/bad.ex")

    assert {:error, :no_module_defined} =
             Instrumenter.inventory("def foo, do: :ok\n", "test/fixtures/no_module.ex")
  end
end
