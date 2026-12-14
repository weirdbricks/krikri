describe "divergence corpus" do
  it "replays 2732-filter-argument-validation" do
    expected, actual, report = divergence_transcripts(2732, "filter-argument-validation")
    assert_equal(expected, actual, report)
  end
end
