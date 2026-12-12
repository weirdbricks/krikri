describe "divergence corpus" do
  it "replays 2604-set-stats-custom-stats-block" do
    expected, actual, report = divergence_transcripts(2604, "set-stats-custom-stats-block")
    assert_equal(expected, actual, report)
  end
end
