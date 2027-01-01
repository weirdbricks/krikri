describe "divergence corpus" do
  it "replays 3865-ternary-dead-branch-recursion" do
    expected, actual, report = divergence_transcripts(3865, "ternary-dead-branch-recursion")
    assert_equal(expected, actual, report)
  end
end
