describe "divergence corpus" do
  it "replays 2340-certmonitor-extract-defined-select" do
    expected, actual, report = divergence_transcripts(2340, "certmonitor-extract-defined-select")
    assert_equal(expected, actual, report)
  end
end
