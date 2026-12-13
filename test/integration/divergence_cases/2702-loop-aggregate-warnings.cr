describe "divergence corpus" do
  it "replays 2702-loop-aggregate-warnings" do
    expected, actual, report = divergence_transcripts(2702, "loop-aggregate-warnings")
    assert_equal(expected, actual, report)
  end
end
