describe "divergence corpus" do
  it "replays 3600-compare-container-with-undefined" do
    expected, actual, report = divergence_transcripts(3600, "compare-container-with-undefined")
    assert_equal(expected, actual, report)
  end
end
