describe "divergence corpus" do
  it "replays 2920-include-legacy-loop-keywords" do
    expected, actual, report = divergence_transcripts(2920, "include-legacy-loop-keywords")
    assert_equal(expected, actual, report)
  end
end
