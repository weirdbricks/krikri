describe "divergence corpus" do
  it "replays 2296-diodonfrost-p10k-registered-loop-result-echo" do
    expected, actual, report = divergence_transcripts(2296, "diodonfrost-p10k-registered-loop-result-echo")
    assert_equal(expected, actual, report)
  end
end
