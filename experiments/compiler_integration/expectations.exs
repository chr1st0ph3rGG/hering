# Independent expectations for experiments/compiler_integration fixtures.
# Pass fixtures were audited against docs/SPEC.md and docs/SUPPORT.md; defect
# fixtures contain the normative expectation that the current implementation
# fails (the finding).  Generated once from source positions/fixture semantics,
# not dynamically from the instrumenter.

%{
  "guards_patterns.ex" => %{
    module: "HeringSpike.GuardsPatterns",
    unsupported: [
      {:condition, 11, 20, "guard expressions are not instrumented; reported unsupported"},
      {:condition, 26, 24, "guard expressions are not instrumented; reported unsupported"}
    ],
    strict: :rejected,
    inventory: [
      {:function, 4, 3, nil},
      {:function, 5, 3, nil},
      {:function, 6, 3, nil},
      {:function, 7, 3, nil},
      {:function, 8, 3, nil},
      {:function, 9, 3, nil},
      {:function, 11, 3, nil},
      {:function, 16, 3, nil},
      {:function, 21, 3, nil},
      {:function, 26, 3, nil},
      {:function, 30, 3, nil},
      {:function, 35, 3, nil},
      {:statement, 4, 34, nil},
      {:statement, 5, 30, nil},
      {:statement, 6, 31, nil},
      {:statement, 7, 31, nil},
      {:statement, 8, 30, nil},
      {:statement, 9, 33, nil},
      {:statement, 12, 5, nil},
      {:statement, 13, 5, nil},
      {:statement, 17, 5, nil},
      {:statement, 18, 5, nil},
      {:statement, 22, 5, nil},
      {:statement, 23, 5, nil},
      {:statement, 27, 5, nil},
      {:statement, 31, 5, nil},
      {:statement, 32, 5, nil},
      {:statement, 36, 5, nil},
      {:statement, 37, 5, nil}
    ],
    hits: %{
      "guard_error" => %{{:function, 7, 3, nil} => 1, {:statement, 7, 31, nil} => 1},
      "guard_other" => %{
        {:function, 6, 3, nil} => 1,
        {:function, 21, 3, nil} => 1,
        {:statement, 6, 31, nil} => 1,
        {:statement, 22, 5, nil} => 1,
        {:statement, 23, 5, nil} => 1
      },
      "guard_positive" => %{
        {:function, 4, 3, nil} => 1,
        {:function, 11, 3, nil} => 1,
        {:statement, 4, 34, nil} => 1,
        {:statement, 12, 5, nil} => 1,
        {:statement, 13, 5, nil} => 1
      },
      "guard_zero" => %{
        {:function, 5, 3, nil} => 1,
        {:function, 16, 3, nil} => 1,
        {:statement, 5, 30, nil} => 1,
        {:statement, 17, 5, nil} => 1,
        {:statement, 18, 5, nil} => 1
      },
      "pattern_error" => %{
        {:function, 9, 3, nil} => 1,
        {:function, 35, 3, nil} => 1,
        {:statement, 9, 33, nil} => 1,
        {:statement, 36, 5, nil} => 1,
        {:statement, 37, 5, nil} => 1
      },
      "pattern_ok" => %{
        {:function, 8, 3, nil} => 1,
        {:function, 30, 3, nil} => 1,
        {:statement, 8, 30, nil} => 1,
        {:statement, 31, 5, nil} => 1,
        {:statement, 32, 5, nil} => 1
      }
    },
    parity: :pass,
    completeness: %{
      "branch" => "complete",
      "condition" => "incomplete",
      "function" => "complete",
      "line" => "complete",
      "statement" => "complete"
    }
  },
  "kernel_decisions.ex" => %{
    module: "HeringSpike.KernelDecisions",
    unsupported: [],
    strict: :ok,
    inventory: [
      {:branch, 4, 27, "else"},
      {:branch, 4, 27, "then"},
      {:branch, 5, 28, "else"},
      {:branch, 5, 28, "then"},
      {:branch, 6, 34, "else"},
      {:branch, 6, 34, "then"},
      {:branch, 7, 31, "else"},
      {:branch, 7, 31, "then"},
      {:branch, 8, 32, "else"},
      {:branch, 8, 32, "then"},
      {:branch, 9, 34, "else"},
      {:branch, 9, 34, "then"},
      {:branch, 12, 25, "evaluated"},
      {:branch, 12, 25, "skipped"},
      {:branch, 17, 26, "evaluated"},
      {:branch, 17, 26, "skipped"},
      {:branch, 22, 15, "evaluated"},
      {:branch, 22, 15, "skipped"},
      {:branch, 27, 25, "evaluated"},
      {:branch, 27, 25, "skipped"},
      {:branch, 32, 26, "evaluated"},
      {:branch, 32, 26, "skipped"},
      {:branch, 37, 15, "evaluated"},
      {:branch, 37, 15, "skipped"},
      {:branch, 42, 15, "evaluated"},
      {:branch, 42, 15, "skipped"},
      {:branch, 47, 15, "evaluated"},
      {:branch, 47, 15, "skipped"},
      {:branch, 52, 17, "evaluated"},
      {:branch, 52, 17, "skipped"},
      {:branch, 58, 9, "selected"},
      {:branch, 59, 9, "selected"},
      {:branch, 60, 9, "selected"},
      {:branch, 68, 12, "selected"},
      {:branch, 69, 12, "selected"},
      {:branch, 73, 41, "else"},
      {:branch, 73, 41, "then"},
      {:branch, 74, 47, "else"},
      {:branch, 74, 47, "then"},
      {:branch, 75, 38, "else"},
      {:branch, 75, 38, "then"},
      {:branch, 75, 64, "else"},
      {:branch, 75, 64, "then"},
      {:branch, 78, 25, "evaluated"},
      {:branch, 78, 25, "skipped"},
      {:condition, 4, 30, "false"},
      {:condition, 4, 30, "true"},
      {:condition, 5, 31, "false"},
      {:condition, 5, 31, "true"},
      {:condition, 6, 37, "false"},
      {:condition, 6, 37, "true"},
      {:condition, 7, 38, "false"},
      {:condition, 7, 38, "true"},
      {:condition, 8, 39, "false"},
      {:condition, 8, 39, "true"},
      {:condition, 9, 41, "false"},
      {:condition, 9, 41, "true"},
      {:condition, 12, 13, "false"},
      {:condition, 12, 13, "true"},
      {:condition, 12, 29, "false"},
      {:condition, 12, 29, "true"},
      {:condition, 17, 13, "false"},
      {:condition, 17, 13, "true"},
      {:condition, 17, 30, "false"},
      {:condition, 17, 30, "true"},
      {:condition, 22, 13, "false"},
      {:condition, 22, 13, "true"},
      {:condition, 22, 19, "false"},
      {:condition, 22, 19, "true"},
      {:condition, 27, 13, "false"},
      {:condition, 27, 13, "true"},
      {:condition, 27, 28, "false"},
      {:condition, 27, 28, "true"},
      {:condition, 32, 13, "false"},
      {:condition, 32, 13, "true"},
      {:condition, 32, 29, "false"},
      {:condition, 32, 29, "true"},
      {:condition, 37, 13, "false"},
      {:condition, 37, 13, "true"},
      {:condition, 37, 18, "false"},
      {:condition, 37, 18, "true"},
      {:condition, 42, 13, "false"},
      {:condition, 42, 13, "true"},
      {:condition, 42, 18, "false"},
      {:condition, 42, 18, "true"},
      {:condition, 47, 13, "false"},
      {:condition, 47, 13, "true"},
      {:condition, 47, 18, "false"},
      {:condition, 47, 18, "true"},
      {:condition, 52, 13, "false"},
      {:condition, 52, 13, "true"},
      {:condition, 52, 20, "false"},
      {:condition, 52, 20, "true"},
      {:condition, 68, 7, "false"},
      {:condition, 68, 7, "true"},
      {:condition, 69, 7, "false"},
      {:condition, 69, 7, "true"},
      {:condition, 73, 33, "false"},
      {:condition, 73, 33, "true"},
      {:condition, 74, 54, "false"},
      {:condition, 74, 54, "true"},
      {:condition, 75, 41, "false"},
      {:condition, 75, 41, "true"},
      {:condition, 75, 67, "false"},
      {:condition, 75, 67, "true"},
      {:condition, 78, 13, "false"},
      {:condition, 78, 13, "true"},
      {:condition, 78, 29, "false"},
      {:condition, 78, 29, "true"},
      {:function, 4, 3, nil},
      {:function, 5, 3, nil},
      {:function, 6, 3, nil},
      {:function, 7, 3, nil},
      {:function, 8, 3, nil},
      {:function, 9, 3, nil},
      {:function, 11, 3, nil},
      {:function, 16, 3, nil},
      {:function, 21, 3, nil},
      {:function, 26, 3, nil},
      {:function, 31, 3, nil},
      {:function, 36, 3, nil},
      {:function, 41, 3, nil},
      {:function, 46, 3, nil},
      {:function, 51, 3, nil},
      {:function, 56, 3, nil},
      {:function, 64, 3, nil},
      {:function, 73, 3, nil},
      {:function, 74, 3, nil},
      {:function, 75, 3, nil},
      {:function, 77, 3, nil},
      {:function, 82, 3, nil},
      {:function, 87, 3, nil},
      {:function, 92, 3, nil},
      {:function, 97, 3, nil},
      {:function, 102, 3, nil},
      {:statement, 4, 27, nil},
      {:statement, 4, 40, nil},
      {:statement, 4, 53, nil},
      {:statement, 5, 28, nil},
      {:statement, 5, 42, nil},
      {:statement, 5, 55, nil},
      {:statement, 6, 34, nil},
      {:statement, 6, 44, nil},
      {:statement, 6, 57, nil},
      {:statement, 7, 31, nil},
      {:statement, 7, 48, nil},
      {:statement, 7, 66, nil},
      {:statement, 8, 32, nil},
      {:statement, 8, 50, nil},
      {:statement, 8, 68, nil},
      {:statement, 9, 34, nil},
      {:statement, 9, 51, nil},
      {:statement, 12, 5, nil},
      {:statement, 13, 5, nil},
      {:statement, 17, 5, nil},
      {:statement, 18, 5, nil},
      {:statement, 22, 5, nil},
      {:statement, 23, 5, nil},
      {:statement, 27, 5, nil},
      {:statement, 28, 5, nil},
      {:statement, 32, 5, nil},
      {:statement, 33, 5, nil},
      {:statement, 37, 5, nil},
      {:statement, 38, 5, nil},
      {:statement, 42, 5, nil},
      {:statement, 43, 5, nil},
      {:statement, 47, 5, nil},
      {:statement, 48, 5, nil},
      {:statement, 52, 5, nil},
      {:statement, 53, 5, nil},
      {:statement, 57, 5, nil},
      {:statement, 58, 12, nil},
      {:statement, 59, 12, nil},
      {:statement, 60, 12, nil},
      {:statement, 65, 5, nil},
      {:statement, 67, 5, nil},
      {:statement, 68, 15, nil},
      {:statement, 69, 15, nil},
      {:statement, 73, 33, nil},
      {:statement, 73, 48, nil},
      {:statement, 73, 66, nil},
      {:statement, 74, 40, nil},
      {:statement, 74, 65, nil},
      {:statement, 74, 84, nil},
      {:statement, 75, 37, nil},
      {:statement, 75, 51, nil},
      {:statement, 75, 60, nil},
      {:statement, 75, 78, nil},
      {:statement, 75, 87, nil},
      {:statement, 78, 5, nil},
      {:statement, 79, 5, nil},
      {:statement, 83, 5, nil},
      {:statement, 84, 5, nil},
      {:statement, 88, 5, nil},
      {:statement, 89, 5, nil},
      {:statement, 93, 5, nil},
      {:statement, 94, 5, nil},
      {:statement, 98, 5, nil},
      {:statement, 99, 5, nil},
      {:statement, 103, 5, nil},
      {:statement, 104, 5, nil}
    ],
    hits: %{
      "and_bad" => %{{:function, 21, 3, nil} => 1, {:statement, 22, 5, nil} => 1},
      "and_false_skip" => %{
        {:branch, 17, 26, "skipped"} => 1,
        {:condition, 17, 13, "false"} => 1,
        {:function, 16, 3, nil} => 1,
        {:function, 87, 3, nil} => 1,
        {:statement, 17, 5, nil} => 1,
        {:statement, 18, 5, nil} => 1,
        {:statement, 88, 5, nil} => 1,
        {:statement, 89, 5, nil} => 1
      },
      "and_true" => %{
        {:branch, 12, 25, "evaluated"} => 1,
        {:condition, 12, 13, "true"} => 1,
        {:condition, 12, 29, "true"} => 1,
        {:function, 11, 3, nil} => 1,
        {:function, 82, 3, nil} => 1,
        {:function, 92, 3, nil} => 1,
        {:statement, 12, 5, nil} => 1,
        {:statement, 13, 5, nil} => 1,
        {:statement, 83, 5, nil} => 1,
        {:statement, 84, 5, nil} => 1,
        {:statement, 93, 5, nil} => 1,
        {:statement, 94, 5, nil} => 1
      },
      "case_selected" => %{
        {:branch, 59, 9, "selected"} => 1,
        {:function, 56, 3, nil} => 1,
        {:statement, 57, 5, nil} => 1,
        {:statement, 59, 12, nil} => 1
      },
      "cond_selected" => %{
        {:branch, 69, 12, "selected"} => 1,
        {:condition, 68, 7, "false"} => 1,
        {:condition, 69, 7, "true"} => 1,
        {:function, 64, 3, nil} => 1,
        {:statement, 65, 5, nil} => 1,
        {:statement, 67, 5, nil} => 1,
        {:statement, 69, 15, nil} => 1
      },
      "if_false" => %{
        {:branch, 5, 28, "else"} => 1,
        {:condition, 5, 31, "false"} => 1,
        {:function, 5, 3, nil} => 1,
        {:statement, 5, 28, nil} => 1,
        {:statement, 5, 55, nil} => 1
      },
      "if_true" => %{
        {:branch, 4, 27, "then"} => 1,
        {:condition, 4, 30, "true"} => 1,
        {:function, 4, 3, nil} => 1,
        {:statement, 4, 27, nil} => 1,
        {:statement, 4, 40, nil} => 1
      },
      "if_truthy_zero" => %{
        {:branch, 6, 34, "then"} => 1,
        {:condition, 6, 37, "true"} => 1,
        {:function, 6, 3, nil} => 1,
        {:statement, 6, 34, nil} => 1,
        {:statement, 6, 44, nil} => 1
      },
      "or_bad" => %{{:function, 36, 3, nil} => 1, {:statement, 37, 5, nil} => 1},
      "or_eval" => %{
        {:branch, 32, 26, "evaluated"} => 1,
        {:condition, 32, 13, "false"} => 1,
        {:condition, 32, 29, "true"} => 1,
        {:function, 31, 3, nil} => 1,
        {:function, 87, 3, nil} => 1,
        {:function, 92, 3, nil} => 1,
        {:statement, 32, 5, nil} => 1,
        {:statement, 33, 5, nil} => 1,
        {:statement, 88, 5, nil} => 1,
        {:statement, 89, 5, nil} => 1,
        {:statement, 93, 5, nil} => 1,
        {:statement, 94, 5, nil} => 1
      },
      "or_skip" => %{
        {:branch, 27, 25, "skipped"} => 1,
        {:condition, 27, 13, "true"} => 1,
        {:function, 26, 3, nil} => 1,
        {:function, 82, 3, nil} => 1,
        {:statement, 27, 5, nil} => 1,
        {:statement, 28, 5, nil} => 1,
        {:statement, 83, 5, nil} => 1,
        {:statement, 84, 5, nil} => 1
      },
      "pipe_if_true" => %{
        {:branch, 73, 41, "then"} => 1,
        {:condition, 73, 33, "true"} => 1,
        {:function, 73, 3, nil} => 1,
        {:statement, 73, 33, nil} => 1,
        {:statement, 73, 48, nil} => 1
      },
      "remote_kernel_unless" => %{
        {:branch, 74, 47, "then"} => 1,
        {:condition, 74, 54, "false"} => 1,
        {:function, 74, 3, nil} => 1,
        {:statement, 74, 40, nil} => 1,
        {:statement, 74, 65, nil} => 1
      },
      "rhs_raises" => %{
        {:branch, 78, 25, "evaluated"} => 1,
        {:condition, 78, 13, "true"} => 1,
        {:function, 77, 3, nil} => 1,
        {:function, 82, 3, nil} => 1,
        {:function, 102, 3, nil} => 1,
        {:statement, 78, 5, nil} => 1,
        {:statement, 83, 5, nil} => 1,
        {:statement, 84, 5, nil} => 1,
        {:statement, 103, 5, nil} => 1,
        {:statement, 104, 5, nil} => 1
      },
      "same_line_two_ifs" => %{
        {:branch, 75, 38, "then"} => 1,
        {:branch, 75, 64, "else"} => 1,
        {:condition, 75, 41, "true"} => 1,
        {:condition, 75, 67, "false"} => 1,
        {:function, 75, 3, nil} => 1,
        {:statement, 75, 37, nil} => 1,
        {:statement, 75, 51, nil} => 1,
        {:statement, 75, 87, nil} => 1
      },
      "truthy_and_nil" => %{
        {:branch, 52, 17, "skipped"} => 1,
        {:condition, 52, 13, "false"} => 1,
        {:function, 51, 3, nil} => 1,
        {:statement, 52, 5, nil} => 1,
        {:statement, 53, 5, nil} => 1
      },
      "truthy_and_zero" => %{
        {:branch, 42, 15, "evaluated"} => 1,
        {:condition, 42, 13, "true"} => 1,
        {:condition, 42, 18, "true"} => 1,
        {:function, 41, 3, nil} => 1,
        {:statement, 42, 5, nil} => 1,
        {:statement, 43, 5, nil} => 1
      },
      "truthy_or_zero" => %{
        {:branch, 47, 15, "skipped"} => 1,
        {:condition, 47, 13, "true"} => 1,
        {:function, 46, 3, nil} => 1,
        {:statement, 47, 5, nil} => 1,
        {:statement, 48, 5, nil} => 1
      },
      "unless_false" => %{
        {:branch, 8, 32, "then"} => 1,
        {:condition, 8, 39, "false"} => 1,
        {:function, 8, 3, nil} => 1,
        {:statement, 8, 32, nil} => 1,
        {:statement, 8, 50, nil} => 1
      },
      "unless_no_else" => %{
        {:branch, 9, 34, "else"} => 1,
        {:condition, 9, 41, "true"} => 1,
        {:function, 9, 3, nil} => 1,
        {:statement, 9, 34, nil} => 1
      },
      "unless_true" => %{
        {:branch, 7, 31, "else"} => 1,
        {:condition, 7, 38, "true"} => 1,
        {:function, 7, 3, nil} => 1,
        {:statement, 7, 31, nil} => 1,
        {:statement, 7, 66, nil} => 1
      }
    },
    parity: :pass,
    completeness: %{
      "branch" => "complete",
      "condition" => "complete",
      "function" => "complete",
      "line" => "complete",
      "statement" => "complete"
    }
  },
  "macro_args.ex" => %{
    module: "HeringSpike.MacroArgs",
    unsupported: [
      {:branch, 8, 3, "macro definitions are not instrumented; reported unsupported"},
      {:branch, 19, 3, "macro definitions are not instrumented; reported unsupported"},
      {:branch, 30, 34, "macro expansion is not instrumented; call reported unsupported"},
      {:branch, 31, 42, "macro expansion is not instrumented; call reported unsupported"},
      {:branch, 32, 31, "macro expansion is not instrumented; call reported unsupported"},
      {:branch, 33, 33, "macro expansion is not instrumented; call reported unsupported"},
      {:branch, 34, 59, "macro expansion is not instrumented; call reported unsupported"},
      {:branch, 35, 60, "macro expansion is not instrumented; call reported unsupported"}
    ],
    strict: :rejected,
    inventory: [
      {:branch, 38, 33, "evaluated"},
      {:branch, 38, 33, "skipped"},
      {:branch, 43, 32, "evaluated"},
      {:branch, 43, 32, "skipped"},
      {:condition, 38, 21, "false"},
      {:condition, 38, 21, "true"},
      {:condition, 38, 36, "false"},
      {:condition, 38, 36, "true"},
      {:condition, 43, 20, "false"},
      {:condition, 43, 20, "true"},
      {:condition, 43, 35, "false"},
      {:condition, 43, 35, "true"},
      {:function, 30, 3, nil},
      {:function, 31, 3, nil},
      {:function, 32, 3, nil},
      {:function, 33, 3, nil},
      {:function, 34, 3, nil},
      {:function, 35, 3, nil},
      {:function, 37, 3, nil},
      {:function, 42, 3, nil},
      {:function, 47, 3, nil},
      {:function, 52, 3, nil},
      {:statement, 30, 34, nil},
      {:statement, 31, 42, nil},
      {:statement, 32, 31, nil},
      {:statement, 33, 33, nil},
      {:statement, 34, 37, nil},
      {:statement, 35, 38, nil},
      {:statement, 38, 5, nil},
      {:statement, 39, 5, nil},
      {:statement, 43, 5, nil},
      {:statement, 44, 5, nil},
      {:statement, 48, 5, nil},
      {:statement, 49, 5, nil},
      {:statement, 53, 5, nil},
      {:statement, 54, 5, nil}
    ],
    hits: %{
      "generated_if_false" => %{{:function, 35, 3, nil} => 1, {:statement, 35, 38, nil} => 1},
      "generated_if_true" => %{{:function, 34, 3, nil} => 1, {:statement, 34, 37, nil} => 1},
      "imported_default_function" => %{
        {:branch, 38, 33, "evaluated"} => 1,
        {:condition, 38, 21, "true"} => 1,
        {:condition, 38, 36, "true"} => 1,
        {:function, 37, 3, nil} => 1,
        {:function, 52, 3, nil} => 1,
        {:statement, 38, 5, nil} => 1,
        {:statement, 39, 5, nil} => 1,
        {:statement, 53, 5, nil} => 1,
        {:statement, 54, 5, nil} => 1
      },
      "imported_default_shape" => %{{:function, 31, 3, nil} => 1, {:statement, 31, 42, nil} => 1},
      "imported_shape" => %{{:function, 30, 3, nil} => 1, {:statement, 30, 34, nil} => 1},
      "local_default_function" => %{
        {:branch, 43, 32, "evaluated"} => 1,
        {:condition, 43, 20, "true"} => 1,
        {:condition, 43, 35, "true"} => 1,
        {:function, 42, 3, nil} => 1,
        {:function, 47, 3, nil} => 1,
        {:function, 52, 3, nil} => 1,
        {:statement, 43, 5, nil} => 1,
        {:statement, 44, 5, nil} => 1,
        {:statement, 48, 5, nil} => 1,
        {:statement, 49, 5, nil} => 1,
        {:statement, 53, 5, nil} => 1,
        {:statement, 54, 5, nil} => 1
      },
      "local_shape" => %{{:function, 32, 3, nil} => 1, {:statement, 32, 31, nil} => 1},
      "private_shape" => %{{:function, 33, 3, nil} => 1, {:statement, 33, 33, nil} => 1}
    },
    parity: :pass,
    completeness: %{
      "branch" => "incomplete",
      "condition" => "unknown",
      "function" => "complete",
      "line" => "complete",
      "statement" => "complete"
    }
  },
  "quotes_unquote.ex" => %{
    module: "HeringSpike.QuotesUnquote",
    parity: :defect,
    findings: ["quote_unquote_runtime_decision_omitted"],
    normative: %{
      strict: :either_ok_or_rejected,
      expected_outcomes: %{
        "runtime_unquote" => {:ok, {:yes, %{unquote_then: 1}}},
        "static_quote" => {:ok, true}
      },
      must_account_line: 19
    }
  },
  "scope_leak_alias.ex" => %{
    module: "HeringSpike.ScopeLeakAlias",
    parity: :defect,
    findings: ["alias_scope_leak_semantics"],
    normative: %{
      unsupported: [{:branch, 12, 14, "macro expansion is not instrumented; call reported unsupported"}],
      strict: :rejected,
      completeness: %{
        "branch" => "incomplete",
        "condition" => "unknown",
        "function" => "complete",
        "line" => "complete",
        "statement" => "complete"
      },
      counts: %{function: 3, branch: 2, statement: 5, condition: 2},
      forbidden: {:sites_on_line, 12, ["branch", "condition"]},
      expected_outcomes: %{
        "alias_else" => {:ok, :raw_andand},
        "alias_then" => {:ok, {:function_pick, :then_value}}
      }
    }
  },
  "scope_leak_import.ex" => %{
    module: "HeringSpike.ScopeLeakImport",
    parity: :defect,
    findings: ["import_scope_leak_inventory"],
    normative: %{
      unsupported: [
        {:branch, 10, 7, "macro expansion is not instrumented; call reported unsupported"},
        {:branch, 21, 9, "macro expansion is not instrumented; call reported unsupported"}
      ],
      strict: :rejected,
      required: [
        {:branch, 12, 7, "then"},
        {:branch, 12, 7, "else"},
        {:condition, 12, 10, "true"},
        {:condition, 12, 10, "false"},
        {:statement, 12, 20, nil},
        {:statement, 12, 37, nil},
        {:branch, 26, 7, "then"},
        {:branch, 26, 7, "else"},
        {:condition, 26, 10, "true"},
        {:condition, 26, 10, "false"},
        {:statement, 26, 20, nil},
        {:statement, 26, 41, nil}
      ],
      completeness: %{
        "branch" => "incomplete",
        "condition" => "unknown",
        "function" => "complete",
        "line" => "complete",
        "statement" => "complete"
      },
      counts: %{function: 5, branch: 10, statement: 16, condition: 10},
      expected_outcomes: %{
        "import_else" => {:ok, :else_yes},
        "import_then" => {:ok, {:custom_if, false, [do: :then_value, else: :then_else]}},
        "nested_after" => {:ok, :after_nested}
      },
      forbidden_unsupported: [{:branch, 12, 7}, {:branch, 26, 7}]
    }
  },
  "shadowed_if_function.ex" => %{
    module: "HeringSpike.ShadowedIfFunction",
    unsupported: [],
    strict: :ok,
    inventory: [
      {:function, 6, 3, nil},
      {:function, 10, 3, nil},
      {:function, 14, 3, nil},
      {:statement, 7, 5, nil},
      {:statement, 11, 5, nil},
      {:statement, 15, 5, nil},
      {:statement, 16, 5, nil}
    ],
    hits: %{
      "if_false" => %{
        {:function, 6, 3, nil} => 1,
        {:function, 14, 3, nil} => 1,
        {:statement, 7, 5, nil} => 1,
        {:statement, 15, 5, nil} => 1,
        {:statement, 16, 5, nil} => 1
      },
      "unless_true" => %{
        {:function, 10, 3, nil} => 1,
        {:function, 14, 3, nil} => 1,
        {:statement, 11, 5, nil} => 1,
        {:statement, 15, 5, nil} => 1,
        {:statement, 16, 5, nil} => 1
      }
    },
    parity: :pass,
    completeness: %{
      "branch" => "complete",
      "condition" => "complete",
      "function" => "complete",
      "line" => "complete",
      "statement" => "complete"
    }
  },
  "shadowed_imported_ops.ex" => %{
    module: "HeringSpike.ShadowedImportedOps",
    parity: :defect,
    findings: ["imported_operator_shadowing_semantics"],
    normative: %{
      unsupported: [
        {:branch, 7, 18, "macro expansion is not instrumented; call reported unsupported"},
        {:branch, 12, 18, "macro expansion is not instrumented; call reported unsupported"},
        {:branch, 17, 15, "macro expansion is not instrumented; call reported unsupported"},
        {:branch, 22, 19, "macro expansion is not instrumented; call reported unsupported"},
        {:branch, 27, 13, "macro expansion is not instrumented; call reported unsupported"},
        {:branch, 32, 13, "macro expansion is not instrumented; call reported unsupported"},
        {:branch, 37, 13, "macro expansion is not instrumented; call reported unsupported"}
      ],
      strict: :rejected,
      completeness: %{
        "branch" => "incomplete",
        "condition" => "unknown",
        "function" => "complete",
        "line" => "complete",
        "statement" => "complete"
      },
      counts: %{function: 7, branch: 0, statement: 14, condition: 0},
      expected_outcomes: %{
        "and" => {:ok, {:result, {:custom_and, true, false}}},
        "andand" => {:ok, {:result, {:custom_andand, 1, 2}}},
        "default_macro_shape" => {:ok, {:result, {:raw_andand, :ok}}},
        "if" => {:ok, {:result, {:custom_if, false, [do: :a, else: :b]}}},
        "or" => {:ok, {:result, {:custom_or, true, false}}},
        "oror" => {:ok, {:result, {:custom_oror, false, 3}}},
        "unless" => {:ok, {:result, {:custom_unless, false, [do: :a, else: :b]}}}
      }
    }
  },
  "shadowed_local_ops.ex" => %{
    module: "HeringSpike.ShadowedLocalOps",
    parity: :defect,
    findings: ["local_operator_shadowing_semantics", "unquote_macro_head_resolution"],
    normative: %{
      unsupported: [
        {:branch, 4, 3, "macro definitions are not instrumented; reported unsupported"},
        {:branch, 8, 3, "macro definitions are not instrumented; reported unsupported"},
        {:branch, 12, 3, "macro definitions are not instrumented; reported unsupported"},
        {:branch, 16, 3, "macro definitions are not instrumented; reported unsupported"},
        {:branch, 20, 3, "macro definitions are not instrumented; reported unsupported"},
        {:branch, 24, 3, "macro definitions are not instrumented; reported unsupported"},
        {:branch, 29, 18, "macro expansion is not instrumented; call reported unsupported"},
        {:branch, 34, 18, "macro expansion is not instrumented; call reported unsupported"},
        {:branch, 39, 15, "macro expansion is not instrumented; call reported unsupported"},
        {:branch, 44, 19, "macro expansion is not instrumented; call reported unsupported"},
        {:branch, 49, 13, "macro expansion is not instrumented; call reported unsupported"},
        {:branch, 54, 13, "macro expansion is not instrumented; call reported unsupported"}
      ],
      strict: :rejected,
      completeness: %{
        "branch" => "incomplete",
        "condition" => "unknown",
        "function" => "complete",
        "line" => "complete",
        "statement" => "complete"
      },
      counts: %{function: 6, branch: 0, statement: 12, condition: 0},
      expected_outcomes: %{
        "and" => {:ok, {:result, {:local_and, true, false}}},
        "andand" => {:ok, {:result, {:local_andand, 1, 2}}},
        "if" => {:ok, {:result, {:local_if, false, [do: :a, else: :b]}}},
        "or" => {:ok, {:result, {:local_or, true, false}}},
        "oror" => {:ok, {:result, {:local_oror, false, 3}}},
        "unless" => {:ok, {:result, {:local_private_unless, false, [do: :a, else: :b]}}}
      }
    }
  },
  "shadowed_qualified_if.ex" => %{
    module: "HeringSpike.ShadowedQualifiedIf",
    unsupported: [
      {:branch, 5, 29, "macro expansion is not instrumented; call reported unsupported"},
      {:branch, 6, 33, "macro expansion is not instrumented; call reported unsupported"}
    ],
    strict: :rejected,
    inventory: [
      {:function, 5, 3, nil},
      {:function, 6, 3, nil},
      {:statement, 5, 22, nil},
      {:statement, 6, 26, nil}
    ],
    hits: %{
      "if" => %{{:function, 5, 3, nil} => 1, {:statement, 5, 22, nil} => 1},
      "unless" => %{{:function, 6, 3, nil} => 1, {:statement, 6, 26, nil} => 1}
    },
    parity: :pass,
    completeness: %{
      "branch" => "incomplete",
      "condition" => "unknown",
      "function" => "complete",
      "line" => "complete",
      "statement" => "complete"
    }
  },
  "tail_position.ex" => %{
    module: "HeringSpike.TailPosition",
    unsupported: [
      {:condition, 12, 14, "tail-position condition result is not instrumented; reported unsupported"}
    ],
    strict: :rejected,
    inventory: [
      {:branch, 12, 10, "evaluated"},
      {:branch, 12, 10, "skipped"},
      {:condition, 12, 5, "false"},
      {:condition, 12, 5, "true"},
      {:function, 4, 3, nil},
      {:function, 5, 3, nil},
      {:function, 6, 3, nil},
      {:function, 8, 3, nil},
      {:function, 9, 3, nil},
      {:function, 11, 3, nil},
      {:function, 15, 3, nil},
      {:statement, 4, 34, nil},
      {:statement, 5, 37, nil},
      {:statement, 6, 38, nil},
      {:statement, 8, 31, nil},
      {:statement, 9, 31, nil},
      {:statement, 12, 5, nil},
      {:statement, 16, 5, nil},
      {:statement, 17, 5, nil}
    ],
    hits: %{
      "tail_boolean_false" => %{
        {:branch, 12, 10, "skipped"} => 1,
        {:condition, 12, 5, "false"} => 1,
        {:function, 6, 3, nil} => 1,
        {:function, 11, 3, nil} => 1,
        {:statement, 6, 38, nil} => 1,
        {:statement, 12, 5, nil} => 1
      },
      "tail_boolean_true" => %{
        {:branch, 12, 10, "evaluated"} => 1,
        {:condition, 12, 5, "true"} => 1,
        {:function, 5, 3, nil} => 1,
        {:function, 11, 3, nil} => 1,
        {:function, 15, 3, nil} => 1,
        {:statement, 5, 37, nil} => 1,
        {:statement, 12, 5, nil} => 1,
        {:statement, 16, 5, nil} => 1,
        {:statement, 17, 5, nil} => 1
      },
      "tail_recursion" => %{
        {:function, 4, 3, nil} => 1,
        {:function, 8, 3, nil} => 1,
        {:function, 9, 3, nil} => 20000,
        {:statement, 4, 34, nil} => 1,
        {:statement, 8, 31, nil} => 1,
        {:statement, 9, 31, nil} => 20000
      }
    },
    parity: :pass,
    completeness: %{
      "branch" => "complete",
      "condition" => "incomplete",
      "function" => "complete",
      "line" => "complete",
      "statement" => "complete"
    }
  }
}
