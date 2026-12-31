Code.require_file("dialyzer_review.exs", __DIR__)
ExUnit.start()

defmodule HeringDialyzerReviewTest do
  use ExUnit.Case, async: true

  @source_file "lib/sample.ex"
  @runtime %{"elixir" => "1.20.5", "otp" => "28", "erts" => "16.4.0.10"}
  @diagnostic {:warn_matching, {~c"lib/sample.ex", 1},
               {:pattern_match, [~c"pattern 'false'", ~c"'true'"]}}

  setup do
    root = Path.join(System.tmp_dir!(), "hering_dialyzer_review_#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(root, "lib"))
    File.write!(Path.join(root, @source_file), "defmodule Sample do\nend\n")
    on_exit(fn -> File.rm_rf!(root) end)
    sha = :crypto.hash(:sha256, File.read!(Path.join(root, @source_file))) |> Base.encode16(case: :lower)

    baseline = %{
      "schema_version" => 1,
      "runtime" => @runtime,
      "reviews" => [%{"file" => @source_file, "source_sha256" => sha, "functions" => ["Sample.run/0"], "reason" => "Test fixture"}]
    }

    %{root: root, baseline: baseline}
  end

  test "exact reviewed diagnostic is accepted", %{root: root, baseline: baseline} do
    assert {1, []} = HeringDialyzerReview.review([@diagnostic], baseline, root, @runtime)
  end

  test "a second identical diagnostic is not hidden", %{root: root, baseline: baseline} do
    assert {1, [@diagnostic]} =
      HeringDialyzerReview.review([@diagnostic, @diagnostic], baseline, root, @runtime)
  end

  test "new diagnostic remains a finding", %{root: root, baseline: baseline} do
    new = {:warn_matching, {~c"lib/sample.ex", 2}, elem(@diagnostic, 2)}
    assert {1, [^new]} = HeringDialyzerReview.review([@diagnostic, new], baseline, root, @runtime)
  end

  test "changed source invalidates review", %{root: root, baseline: baseline} do
    File.write!(Path.join(root, @source_file), "defmodule Changed do\nend\n")
    assert {0, [@diagnostic]} = HeringDialyzerReview.review([@diagnostic], baseline, root, @runtime)
  end

  test "runtime change invalidates review", %{root: root, baseline: baseline} do
    assert {0, [@diagnostic]} =
      HeringDialyzerReview.review([@diagnostic], baseline, root, %{@runtime | "otp" => "29"})
  end

  test "no findings is successful", %{root: root, baseline: baseline} do
    assert {0, []} = HeringDialyzerReview.review([], baseline, root, @runtime)
  end
end
