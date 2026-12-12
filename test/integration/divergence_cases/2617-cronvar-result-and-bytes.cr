describe "divergence corpus" do
  it "replays 2617-cronvar-result-and-bytes" do
    expected, actual, report = divergence_transcripts(2617, "cronvar-result-and-bytes")
    assert_equal(expected, actual, report)
  end
end
