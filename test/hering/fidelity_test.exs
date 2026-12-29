defmodule Hering.FidelityTest do
  use ExUnit.Case, async: false

  alias Hering.{Runtime, Session}

  @guards_source """
  defmodule HeringFidelity.Guards do
    def classify(x) when is_integer(x) and x > 10, do: :big
    def classify(x) when is_integer(x), do: :small
    def classify(_x), do: :other

    def safe_elem(t) when elem(t, 0) > 5, do: :gt
    def safe_elem(_t), do: :other

    def guarded_case(x) do
      case x do
        y when is_integer(y) -> :int
        _ -> :not_int
      end
    end

    def guarded_fn(x) do
      f = fn
        y when y > 0 -> :pos
        _ -> :nonpos
      end

      f.(x)
    end
  end
  """

  @macro_source """
  defmodule HeringFidelity.MacroFlow do
    defmacro twice(expr) do
      quote do
        value = unquote(expr)
        {value, value}
      end
    end

    def run(x) do
      twice(x + 1)
    end
  end
  """

  @receive_source """
  defmodule HeringFidelity.ReceiveFlow do
    def timeout do
      receive do
        {:msg, v} -> {:got, v}
      after
        0 -> :timeout
      end
    end

    def with_message do
      send(self(), {:msg, 42})

      receive do
        {:msg, v} -> {:got, v}
      after
        10 -> :timeout
      end
    end
  end
  """

  @try_source """
  defmodule HeringFidelity.TryFlow do
    def run(kind) do
      send(self(), {:start, kind})

      result =
        try do
          attempt(kind)
        rescue
          e in ArgumentError -> {:rescued, Exception.message(e)}
        after
          send(self(), :after)
        end

      send(self(), {:result, result})
      result
    end

    defp attempt(:ok), do: :ok_value
    defp attempt(:raise), do: raise(ArgumentError, "bad arg")
    defp attempt(:throw), do: throw(:thrown_value)
  end
  """

  @tail_rec_source """
  defmodule HeringFidelity.TailRec do
    def sum(0, acc), do: acc
    def sum(n, acc), do: sum(n - 1, acc + n)
  end
  """

  @side_effects_source """
  defmodule HeringFidelity.SideEffects do
    def run do
      send(self(), {:step, 1})
      send(self(), {:step, 2})
      send(self(), {:step, 3})
      :done
    end

    def early do
      send(self(), :before_throw)
      throw({:halt, 7})
    end
  end
  """

  @defaults_source """
  defmodule HeringFidelity.Defaults do
    def run(x \\\\ length([1, 2])) do
      x
    end
  end
  """

  defp purge(module) do
    :code.purge(module)
    :code.delete(module)
    :code.purge(module)
    :ok
  end

  defp drain do
    receive do
      message -> [message | drain()]
    after
      0 -> []
    end
  end

  defp capture(fun) do
    drain()

    outcome =
      try do
        {:ok, fun.()}
      rescue
        exception -> {:raise, exception.__struct__, Exception.message(exception)}
      catch
        kind, value -> {:caught, kind, value}
      end

    {outcome, drain()}
  end

  defp baseline(source, module, fun) do
    purge(module)

    try do
      [{^module, _}] = Code.compile_string(source, "fidelity_baseline.ex")
      capture(fn -> fun.(module) end)
    after
      purge(module)
    end
  end

  defp instrumented(source, file, fun) do
    {:ok, session} = Session.start_source(source, file)

    try do
      result = capture(fn -> fun.(session.module) end)
      {:ok, report} = Session.finish(session, :manual)
      {result, report}
    after
      Session.stop(session)
    end
  end

  defp assert_same(source, file, module, fun) do
    expected = baseline(source, module, fun)
    {actual, report} = instrumented(source, file, fun)
    assert actual == expected
    report
  end

  defp unsupported_where(report, kind, substring) do
    report["unsupported"]
    |> Enum.filter(&(&1["kind"] == kind and String.contains?(&1["reason"], substring)))
    |> Enum.map(&{&1["line"], &1["column"]})
    |> Enum.sort()
  end

  defp function_hits(report) do
    Map.new(
      Enum.filter(report["sites"], &(&1["kind"] == "function")),
      &{&1["line"], &1["hits"]}
    )
  end

  defp line_statement_hits(report, line) do
    report["sites"]
    |> Enum.filter(&(&1["kind"] == "statement" and &1["line"] == line))
    |> Enum.map(& &1["hits"])
    |> Enum.sum()
  end

  describe "guards" do
    test "guard outcomes match baseline and guards are reported unsupported" do
      calls = [
        {& &1.classify(11), :big},
        {& &1.classify(5), :small},
        {& &1.classify(:atom), :other},
        {& &1.classify("text"), :other},
        {& &1.safe_elem({10, 0}), :gt},
        {& &1.safe_elem({1, 0}), :other},
        {& &1.guarded_case(1), :int},
        {& &1.guarded_case(:a), :not_int},
        {& &1.guarded_fn(1), :pos},
        {& &1.guarded_fn(-1), :nonpos}
      ]

      for {call, _expected_result} <- calls do
        report =
          assert_same(@guards_source, "test/fixtures/guards.ex", HeringFidelity.Guards, call)

        assert unsupported_where(report, "condition", "guard") == [
                 {2, 19},
                 {3, 19},
                 {6, 20},
                 {11, 9},
                 {18, 9}
               ]
      end

      report =
        instrumented(@guards_source, "test/fixtures/guards.ex", fn mod -> mod.classify(11) end)
        |> elem(1)

      assert function_hits(report)[2] == 1
      assert function_hits(report)[3] == 0
      assert function_hits(report)[4] == 0

      assert {:error, {:unsupported, entries}} =
               Session.start_source(@guards_source, "test/fixtures/guards.ex", strict: true)

      assert length(entries) == 5
      assert Enum.all?(entries, &(&1["kind"] == "condition" and &1["reason"] =~ "guard"))
    end

    test "guard failures that raise inside the guard fall through like baseline" do
      assert_same(@guards_source, "test/fixtures/guards.ex", HeringFidelity.Guards, fn mod ->
        mod.safe_elem(:not_a_tuple)
      end)
    end
  end

  describe "macro expansion" do
    test "behaviour matches baseline and macro definition/call are reported unsupported" do
      report1 =
        assert_same(@macro_source, "test/fixtures/macro.ex", HeringFidelity.MacroFlow, fn mod ->
          mod.run(1)
        end)

      assert unsupported_where(report1, "branch", "macro definition") == [{2, 3}]
      assert unsupported_where(report1, "branch", "macro expansion") == [{10, 5}]

      report2 =
        assert_same(@macro_source, "test/fixtures/macro.ex", HeringFidelity.MacroFlow, fn mod ->
          mod.run(-1)
        end)

      assert unsupported_where(report2, "branch", "macro") == [{2, 3}, {10, 5}]

      assert {:error, {:unsupported, entries}} =
               Session.start_source(@macro_source, "test/fixtures/macro.ex", strict: true)

      assert Enum.map(entries, &{&1["line"], &1["column"]}) |> Enum.sort() == [{2, 3}, {10, 5}]
    end
  end

  describe "receive" do
    test "timeout and message selection match baseline; receive decisions unsupported" do
      report1 =
        assert_same(
          @receive_source,
          "test/fixtures/receive.ex",
          HeringFidelity.ReceiveFlow,
          fn mod ->
            mod.timeout()
          end
        )

      assert unsupported_where(report1, "branch", "receive") == [{3, 5}, {13, 5}]

      report2 =
        assert_same(
          @receive_source,
          "test/fixtures/receive.ex",
          HeringFidelity.ReceiveFlow,
          fn mod ->
            mod.with_message()
          end
        )

      assert unsupported_where(report2, "branch", "receive") == [{3, 5}, {13, 5}]
      assert line_statement_hits(report2, 4) == 0
      assert line_statement_hits(report2, 13) == 1

      assert {:error, {:unsupported, _}} =
               Session.start_source(@receive_source, "test/fixtures/receive.ex", strict: true)
    end
  end

  describe "try/rescue/after" do
    test "values, rescued errors, throws and message order match baseline" do
      for kind <- [:ok, :raise, :throw] do
        report =
          assert_same(@try_source, "test/fixtures/try.ex", HeringFidelity.TryFlow, fn mod ->
            mod.run(kind)
          end)

        assert unsupported_where(report, "branch", "try") == [{6, 7}]
      end

      report =
        instrumented(@try_source, "test/fixtures/try.ex", fn mod -> mod.run(:ok) end) |> elem(1)

      assert line_statement_hits(report, 7) == 1
      assert line_statement_hits(report, 11) == 1
      assert function_hits(report)[18] == 1
      assert function_hits(report)[19] == 0
      assert function_hits(report)[20] == 0

      assert {:error, {:unsupported, _}} =
               Session.start_source(@try_source, "test/fixtures/try.ex", strict: true)
    end
  end

  describe "tail recursion" do
    test "100000 tail calls produce identical result and exact entry counts" do
      report =
        assert_same(
          @tail_rec_source,
          "test/fixtures/tail_rec.ex",
          HeringFidelity.TailRec,
          fn mod ->
            mod.sum(100_000, 0)
          end
        )

      assert report["unsupported"] == []
      assert function_hits(report) == %{2 => 1, 3 => 100_000}
      assert line_statement_hits(report, 2) == 1
      assert line_statement_hits(report, 3) == 100_000
    end
  end

  describe "side effects and thrown values" do
    test "message order and thrown terms match baseline" do
      report1 =
        assert_same(
          @side_effects_source,
          "test/fixtures/side_effects.ex",
          HeringFidelity.SideEffects,
          fn mod -> mod.run() end
        )

      assert report1["unsupported"] == []

      for line <- [3, 4, 5, 6] do
        assert line_statement_hits(report1, line) == 1
      end

      report2 =
        assert_same(
          @side_effects_source,
          "test/fixtures/side_effects.ex",
          HeringFidelity.SideEffects,
          fn mod -> mod.early() end
        )

      assert report2["unsupported"] == []
      assert line_statement_hits(report2, 10) == 1
      assert line_statement_hits(report2, 11) == 1
    end
  end

  describe "default arguments" do
    test "compound default expressions are reported unsupported but behaviour matches" do
      report1 =
        assert_same(
          @defaults_source,
          "test/fixtures/defaults.ex",
          HeringFidelity.Defaults,
          fn mod ->
            mod.run()
          end
        )

      assert unsupported_where(report1, "statement", "default argument") == [{2, 16}]

      report2 =
        assert_same(
          @defaults_source,
          "test/fixtures/defaults.ex",
          HeringFidelity.Defaults,
          fn mod ->
            mod.run(5)
          end
        )

      assert unsupported_where(report2, "statement", "default argument") == [{2, 16}]

      assert {:error, {:unsupported, entries}} =
               Session.start_source(@defaults_source, "test/fixtures/defaults.ex", strict: true)

      assert [{2, 16}] =
               Enum.map(entries, &{&1["line"], &1["column"]}) |> Enum.sort()
    end
  end

  describe "strict mode" do
    test "accepts the clean decisions fixture without unsupported entries" do
      assert {:ok, report} =
               Session.run_fixture("harness/fixtures/decisions.ex", "then", strict: true)

      assert report["unsupported"] == []
      assert report["result"] === "yes"
    end
  end

  describe "runtime finalization" do
    @wp24_source """
    defmodule HeringWP24SessionFixture do
      def run(:stress) do
        tasks =
          for _ <- 1..20 do
            Task.async(fn ->
              for _ <- 1..1000, do: step()
            end)
          end

        Enum.each(tasks, &Task.await(&1, 30_000))
        :stress_done
      end

      def run(:simple), do: :simple_done

      def step do
        :ok
      end
    end
    """

    test "session report path marks evidence incomplete when a known writer stays alive" do
      assert {:ok, session} = Session.start_source(@wp24_source, "test/fixtures/wp24.ex")
      assert apply(session.module, :run, [:simple]) == :simple_done
      parent = self()
      ready = make_ref()
      site = Enum.find(session.sites, &(&1["kind"] == "function"))

      lingering =
        spawn(fn ->
          Runtime.record(session.run.token, site["id"])
          send(parent, {:lingering_ready, self(), ready})

          receive do
            :stop -> :ok
          end
        end)

      assert_receive {:lingering_ready, ^lingering, ^ready}, 5_000

      try do
        assert {:ok, report} = Session.finish(session, :lingering_writer)

        assert report["completeness"] ==
                 %{
                   "line" => "incomplete",
                   "statement" => "incomplete",
                   "function" => "incomplete",
                   "branch" => "incomplete",
                   "condition" => "incomplete"
                 }

        assert Hering.Report.validate!(report) == report
        assert {:error, {:finalization_failed, :closed}} = Session.finish(session, :second)
      after
        send(lingering, :stop)
      end
    end

    test "session report path finalizes once with exact joined counts and derived line counts" do
      assert {:ok, session} = Session.start_source(@wp24_source, "test/fixtures/wp24.ex")
      assert apply(session.module, :run, [:stress]) == :stress_done

      assert {:ok, report} = Session.finish(session, :stress_done)
      assert report["result"] === :stress_done

      function_hits =
        Map.new(
          Enum.filter(report["sites"], &(&1["kind"] == "function")),
          &{&1["line"], &1["hits"]}
        )

      assert function_hits[16] == 20_000

      line17 = Enum.filter(report["sites"], &(&1["kind"] == "line" and &1["line"] == 17))
      assert [%{"hits" => 20_000}] = line17

      statement_line17 =
        Enum.filter(report["sites"], &(&1["kind"] == "statement" and &1["line"] == 17))

      assert Enum.map(statement_line17, & &1["hits"]) == [20_000]

      assert Hering.Report.validate!(report) == report

      assert {:error, {:finalization_failed, :closed}} = Session.finish(session, :second)
      assert :ok = Session.stop(session)
      assert :ok = Session.stop(session)
    end

    test "session finalization fails visibly on invalidation and later runs recover" do
      assert {:ok, session1} = Session.start_source(@wp24_source, "test/fixtures/wp24.ex")
      assert :ok = Runtime.record(session1.run.token, "missing-site")

      assert {:error, {:finalization_failed, {:incomplete, _reason}}} =
               Session.finish(session1, :manual)

      assert {:error, {:finalization_failed, :closed}} = Session.finish(session1, :again)

      assert {:ok, report} = Session.run_fixture("harness/fixtures/decisions.ex", "then")
      assert report["result"] === "yes"
    end

    test "session finalization fails visibly after registry loss in isolated BEAM and later runs recover" do
      ebin = Application.app_dir(:hering, "ebin")

      script = ~S'''
      source = """
      defmodule HeringWP24RegistryFixture do
        def run(_scenario), do: :registry_loss_fixture
      end
      """

      {:ok, session} = Hering.Session.start_source(source, "test/fixtures/wp24_registry.ex")
      registry = Process.whereis(Hering.Runtime.Registry)
      ref = Process.monitor(registry)
      Process.exit(registry, :kill)

      receive do
        {:DOWN, ^ref, :process, ^registry, :killed} -> :ok
      after
        5000 -> raise "registry owner did not terminate"
      end

      {:error, {:finalization_failed, :registry_unavailable}} =
        Hering.Session.finish(session, :manual)

      {:ok, report} = Hering.Session.run_fixture("harness/fixtures/decisions.ex", "then")
      "yes" = report["result"]
      IO.puts("REGISTRY_LOSS_OK")
      '''

      {output, status} =
        System.cmd(System.find_executable("elixir"), ["-pa", ebin, "-e", script],
          stderr_to_stdout: true
        )

      assert status == 0, output
      assert output =~ "REGISTRY_LOSS_OK"
    end
  end
end
