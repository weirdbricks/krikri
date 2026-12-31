describe "divergence corpus" do
  it "replays 3715-computed-index-error-propagation" do
    expected, actual, report = divergence_transcripts(3715, "computed-index-error-propagation")
    assert_equal(expected, actual, report)
  end
end
