describe "divergence corpus" do
  it "replays 3917-equal-delimiter-validation" do
    expected, actual, report = divergence_transcripts(3917, "equal-delimiter-validation")
    assert_equal(expected, actual, report)
  end
end
