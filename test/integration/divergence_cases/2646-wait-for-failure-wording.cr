describe "divergence corpus" do
  it "replays 2646-wait-for-failure-wording" do
    expected, actual, report = divergence_transcripts(2646, "wait-for-failure-wording")
    assert_equal(expected, actual, report)
  end
end
