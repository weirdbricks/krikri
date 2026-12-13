describe "divergence corpus" do
  it "replays 2596-include-load-failure-rescue" do
    expected, actual, report = divergence_transcripts(2596, "include-load-failure-rescue")
    assert_equal(expected, actual, report)
  end
end
