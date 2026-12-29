describe "divergence corpus" do
  it "replays 3646-async-result-tests-semantics" do
    expected, actual, report = divergence_transcripts(3646, "async-result-tests-semantics")
    assert_equal(expected, actual, report)
  end
end
