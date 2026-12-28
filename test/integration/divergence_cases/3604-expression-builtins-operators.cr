describe "divergence corpus" do
  it "replays 3604-expression-builtins-operators" do
    expected, actual, report = divergence_transcripts(3604, "expression-builtins-operators")
    assert_equal(expected, actual, report)
  end
end
