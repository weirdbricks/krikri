describe "divergence corpus" do
  it "replays 2984-raw-reuses-control-master" do
    expected, actual, report = divergence_transcripts(2984, "raw-reuses-control-master")
    assert_equal(expected, actual, report)
  end
end
