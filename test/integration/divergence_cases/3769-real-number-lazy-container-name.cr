describe "divergence corpus" do
  it "replays 3769-real-number-lazy-container-name" do
    expected, actual, report = divergence_transcripts(3769, "real-number-lazy-container-name")
    assert_equal(expected, actual, report)
  end
end
