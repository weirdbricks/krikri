describe "divergence corpus" do
  it "replays 3957-comparison-retype-side-effect" do
    expected, actual, report = divergence_transcripts(3957, "comparison-retype-side-effect")
    assert_equal(expected, actual, report)
  end
end
