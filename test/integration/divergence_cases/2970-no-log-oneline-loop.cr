describe "divergence corpus" do
  it "replays 2970-no-log-oneline-loop" do
    expected, actual, report = divergence_transcripts(2970, "no-log-oneline-loop")
    assert_equal(expected, actual, report)
  end
end
