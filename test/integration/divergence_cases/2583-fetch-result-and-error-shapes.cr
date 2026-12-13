describe "divergence corpus" do
  it "replays 2583-fetch-result-and-error-shapes" do
    expected, actual, report = divergence_transcripts(2583, "fetch-result-and-error-shapes")
    assert_equal(expected, actual, report)
  end
end
